//+------------------------------------------------------------------+
//| Gold Breakout EA - XAUUSD Multi-Strategy                         |
//| Philosophy:                                                      |
//|   - Daily S/R breakout entries                                   |
//|   - Every trade has SL + TP from the start                       |
//|   - Trailing SL to lock profits                                  |
//|   - Multiple strategies working together for stability           |
//|   - NO martingale, NO grid, NO recovery systems                  |
//+------------------------------------------------------------------+
#property copyright "naelchris 2026"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

//--- Input parameters
input group "General"
input double InpRiskPct          = 1.0;     // Risk % per trade
input int    InpMagicNumber      = 777001;  // Magic Number
input int    InpMaxTotalTrades   = 5;       // Max total open trades (all strategies)
input double InpMaxDrawdownPct   = 20.0;    // Hard stop: close all if DD >= X%

input group "Daily S/R Detection"
input int    InpSRLookbackDays   = 10;      // Days to look back for S/R
input double InpSRZoneATRMult    = 0.3;     // S/R zone thickness (x daily ATR)

input group "Breakout Settings"
input double InpBreakoutBuffer   = 0.5;     // Breakout confirmation buffer (x ATR)
input int    InpBreakoutConfirm  = 2;       // Bars above/below level to confirm

input group "SL / TP"
input double InpSLATRMult        = 1.5;     // SL = X * ATR(14)
input double InpTPATRMult        = 3.0;     // TP = X * ATR(14)
input int    InpATRPeriod        = 14;      // ATR Period

input group "Trailing Stop"
input bool   InpUseTrailing      = true;    // Enable trailing stop
input double InpTrailATRMult     = 1.0;     // Trail distance = X * ATR
input bool   InpBreakEvenOn1R    = true;    // Move SL to BE at 1R profit

input group "Strategy Toggles"
input bool   InpS1_HighBreakout  = true;    // S1: Previous day high breakout
input bool   InpS2_LowBreakout   = true;    // S2: Previous day low breakout
input bool   InpS3_RangeBreakout = true;    // S3: Narrow range day breakout
input bool   InpS4_AsianBreak    = true;    // S4: Asian session range breakout
input bool   InpS5_PullbackEntry = true;    // S5: Breakout + pullback reentry
input bool   InpS6_MomentumBurst = true;    // S6: Volume + momentum breakout
input bool   InpS7_WeeklyLevel   = true;    // S7: Weekly high/low breakout

input group "Session Times (broker time)"
input int    InpAsianStart       = 0;       // Asian session start hour
input int    InpAsianEnd         = 8;       // Asian session end hour
input int    InpTradeStartHour   = 8;       // Trading start hour
input int    InpTradeEndHour     = 20;      // Trading end hour

input group "Visuals"
input bool   InpShowDashboard    = true;    // Show Dashboard
input bool   InpDrawLevels       = true;    // Draw S/R levels

//--- Global variables
CTrade trade;
int handleATR, handleATR_D1, handleRSI, handleVolSMA;

double peakEquity = 0;

//--- Daily levels
double prevDayHigh = 0, prevDayLow = 0, prevDayClose = 0;
double prevDayRange = 0;
double asianHigh = 0, asianLow = 0;
double weeklyHigh = 0, weeklyLow = 0;

//--- Support/Resistance arrays
double supportLevels[];
double resistanceLevels[];
int numSupports = 0, numResistances = 0;

//--- Strategy tracking
struct StrategyState
{
   bool triggered;     // has this strategy fired today?
   datetime lastTrade; // last trade time
};
StrategyState stratState[7];

//--- Daily reset tracking
datetime lastDayProcessed = 0;

//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(30); // gold needs wider deviation
   trade.SetTypeFilling(ORDER_FILLING_IOC);

   handleATR    = iATR(_Symbol, PERIOD_CURRENT, InpATRPeriod);
   handleATR_D1 = iATR(_Symbol, PERIOD_D1, InpATRPeriod);
   handleRSI    = iRSI(_Symbol, PERIOD_CURRENT, 14, PRICE_CLOSE);

   if(handleATR == INVALID_HANDLE || handleATR_D1 == INVALID_HANDLE || handleRSI == INVALID_HANDLE)
   {
      Print("Error creating indicator handles");
      return INIT_FAILED;
   }

   peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);

   for(int i = 0; i < 7; i++)
   {
      stratState[i].triggered = false;
      stratState[i].lastTrade = 0;
   }

   Print(StringFormat("Gold Breakout EA | Balance: %.2f | Risk: %.1f%% | 7 strategies",
         AccountInfoDouble(ACCOUNT_BALANCE), InpRiskPct));
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(handleATR);
   IndicatorRelease(handleATR_D1);
   IndicatorRelease(handleRSI);
   ObjectsDeleteAll(0, "GBE_");
}

//+------------------------------------------------------------------+
//| Get ATR value                                                    |
//+------------------------------------------------------------------+
double GetATR()
{
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(handleATR, 0, 0, 3, buf) < 3) return 0;
   return buf[1];
}

double GetDailyATR()
{
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(handleATR_D1, 0, 0, 3, buf) < 3) return 0;
   return buf[1];
}

double GetRSI()
{
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(handleRSI, 0, 0, 3, buf) < 3) return 50;
   return buf[1];
}

//+------------------------------------------------------------------+
//| Calculate previous day's high, low, close                        |
//+------------------------------------------------------------------+
void CalcDailyLevels()
{
   double h[], l[], c[];
   ArraySetAsSeries(h, true);
   ArraySetAsSeries(l, true);
   ArraySetAsSeries(c, true);

   if(CopyHigh(_Symbol, PERIOD_D1, 1, 1, h) < 1) return;
   if(CopyLow(_Symbol, PERIOD_D1, 1, 1, l) < 1) return;
   if(CopyClose(_Symbol, PERIOD_D1, 1, 1, c) < 1) return;

   prevDayHigh  = h[0];
   prevDayLow   = l[0];
   prevDayClose = c[0];
   prevDayRange = prevDayHigh - prevDayLow;
}

//+------------------------------------------------------------------+
//| Calculate Asian session range                                    |
//+------------------------------------------------------------------+
void CalcAsianRange()
{
   MqlDateTime dt;
   TimeCurrent(dt);

   asianHigh = 0;
   asianLow  = DBL_MAX;

   //--- Look back through today's bars to find Asian session range
   for(int i = 1; i < 200; i++)
   {
      datetime barTime = iTime(_Symbol, PERIOD_CURRENT, i);
      MqlDateTime barDt;
      TimeToStruct(barTime, barDt);

      //--- Only today's bars
      if(barDt.day != dt.day) break;

      if(barDt.hour >= InpAsianStart && barDt.hour < InpAsianEnd)
      {
         double h = iHigh(_Symbol, PERIOD_CURRENT, i);
         double l = iLow(_Symbol, PERIOD_CURRENT, i);
         if(h > asianHigh) asianHigh = h;
         if(l < asianLow) asianLow = l;
      }
   }

   if(asianLow == DBL_MAX) asianLow = 0;
}

//+------------------------------------------------------------------+
//| Calculate weekly high/low                                        |
//+------------------------------------------------------------------+
void CalcWeeklyLevels()
{
   double h[], l[];
   ArraySetAsSeries(h, true);
   ArraySetAsSeries(l, true);

   if(CopyHigh(_Symbol, PERIOD_W1, 1, 1, h) < 1) return;
   if(CopyLow(_Symbol, PERIOD_W1, 1, 1, l) < 1) return;

   weeklyHigh = h[0];
   weeklyLow  = l[0];
}

//+------------------------------------------------------------------+
//| Build support/resistance from multi-day highs and lows           |
//+------------------------------------------------------------------+
void BuildSRLevels()
{
   ArrayResize(supportLevels, 0);
   ArrayResize(resistanceLevels, 0);

   double dailyATR = GetDailyATR();
   double zoneTol = dailyATR * InpSRZoneATRMult;

   double highs[], lows[];
   ArraySetAsSeries(highs, true);
   ArraySetAsSeries(lows, true);

   if(CopyHigh(_Symbol, PERIOD_D1, 1, InpSRLookbackDays, highs) < InpSRLookbackDays) return;
   if(CopyLow(_Symbol, PERIOD_D1, 1, InpSRLookbackDays, lows) < InpSRLookbackDays) return;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   //--- Collect resistance levels (daily highs above price)
   for(int i = 0; i < InpSRLookbackDays; i++)
   {
      if(highs[i] > bid)
      {
         bool duplicate = false;
         for(int j = 0; j < ArraySize(resistanceLevels); j++)
            if(MathAbs(highs[i] - resistanceLevels[j]) < zoneTol)
            { duplicate = true; break; }
         if(!duplicate)
         {
            int sz = ArraySize(resistanceLevels);
            ArrayResize(resistanceLevels, sz + 1);
            resistanceLevels[sz] = highs[i];
         }
      }
   }

   //--- Collect support levels (daily lows below price)
   for(int i = 0; i < InpSRLookbackDays; i++)
   {
      if(lows[i] < bid)
      {
         bool duplicate = false;
         for(int j = 0; j < ArraySize(supportLevels); j++)
            if(MathAbs(lows[i] - supportLevels[j]) < zoneTol)
            { duplicate = true; break; }
         if(!duplicate)
         {
            int sz = ArraySize(supportLevels);
            ArrayResize(supportLevels, sz + 1);
            supportLevels[sz] = lows[i];
         }
      }
   }

   numResistances = ArraySize(resistanceLevels);
   numSupports = ArraySize(supportLevels);
   if(numResistances > 0) ArraySort(resistanceLevels);
   if(numSupports > 0) ArraySort(supportLevels);
}

//+------------------------------------------------------------------+
//| Lot sizing based on risk %                                       |
//+------------------------------------------------------------------+
double CalcLotSize(double slDistance)
{
   if(slDistance <= 0) return 0.01;

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskAmount = balance * (InpRiskPct / 100.0);

   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0 || tickValue <= 0) return 0.01;

   double lots = riskAmount / (slDistance / tickSize * tickValue);

   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   lots = MathMax(lots, minLot);
   lots = MathMin(lots, maxLot);
   lots = MathRound(lots / lotStep) * lotStep;
   return NormalizeDouble(lots, 2);
}

//+------------------------------------------------------------------+
//| Count open trades for this EA                                    |
//+------------------------------------------------------------------+
int CountTrades()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetSymbol(i) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
         count++;
   return count;
}

//+------------------------------------------------------------------+
//| Check if within trading hours                                    |
//+------------------------------------------------------------------+
bool IsTradeHour()
{
   MqlDateTime dt;
   TimeCurrent(dt);
   return (dt.hour >= InpTradeStartHour && dt.hour < InpTradeEndHour);
}

//+------------------------------------------------------------------+
//| Open a BUY trade with SL and TP                                  |
//+------------------------------------------------------------------+
bool OpenBuy(double slDist, double tpDist, string comment)
{
   if(CountTrades() >= InpMaxTotalTrades) return false;

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double sl = NormalizeDouble(ask - slDist, _Digits);
   double tp = NormalizeDouble(ask + tpDist, _Digits);
   double lots = CalcLotSize(slDist);

   if(lots <= 0) return false;

   return trade.Buy(lots, _Symbol, ask, sl, tp, comment);
}

//+------------------------------------------------------------------+
//| Open a SELL trade with SL and TP                                 |
//+------------------------------------------------------------------+
bool OpenSell(double slDist, double tpDist, string comment)
{
   if(CountTrades() >= InpMaxTotalTrades) return false;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double sl = NormalizeDouble(bid + slDist, _Digits);
   double tp = NormalizeDouble(bid - tpDist, _Digits);
   double lots = CalcLotSize(slDist);

   if(lots <= 0) return false;

   return trade.Sell(lots, _Symbol, bid, sl, tp, comment);
}

//+------------------------------------------------------------------+
//| S1: Previous Day High Breakout                                   |
//+------------------------------------------------------------------+
void Strategy1_HighBreakout(double atr, double close1, double close2)
{
   if(!InpS1_HighBreakout || stratState[0].triggered) return;
   if(prevDayHigh <= 0) return;

   double buffer = atr * InpBreakoutBuffer;

   //--- Price breaks above previous day high with confirmation
   if(close1 > prevDayHigh + buffer && close2 <= prevDayHigh + buffer)
   {
      double slDist = atr * InpSLATRMult;
      double tpDist = atr * InpTPATRMult;

      if(OpenBuy(slDist, tpDist, "S1:PDH Break"))
      {
         stratState[0].triggered = true;
         stratState[0].lastTrade = TimeCurrent();
         Print(StringFormat("S1: BUY - Prev Day High %.2f broken", prevDayHigh));
      }
   }
}

//+------------------------------------------------------------------+
//| S2: Previous Day Low Breakout                                    |
//+------------------------------------------------------------------+
void Strategy2_LowBreakout(double atr, double close1, double close2)
{
   if(!InpS2_LowBreakout || stratState[1].triggered) return;
   if(prevDayLow <= 0) return;

   double buffer = atr * InpBreakoutBuffer;

   if(close1 < prevDayLow - buffer && close2 >= prevDayLow - buffer)
   {
      double slDist = atr * InpSLATRMult;
      double tpDist = atr * InpTPATRMult;

      if(OpenSell(slDist, tpDist, "S2:PDL Break"))
      {
         stratState[1].triggered = true;
         stratState[1].lastTrade = TimeCurrent();
         Print(StringFormat("S2: SELL - Prev Day Low %.2f broken", prevDayLow));
      }
   }
}

//+------------------------------------------------------------------+
//| S3: Narrow Range Day Breakout                                    |
//| If yesterday's range was < 0.5x avg, expect expansion today      |
//+------------------------------------------------------------------+
void Strategy3_RangeBreakout(double atr, double close1)
{
   if(!InpS3_RangeBreakout || stratState[2].triggered) return;

   double dailyATR = GetDailyATR();
   if(dailyATR <= 0 || prevDayRange <= 0) return;

   //--- Narrow range: yesterday's range < 50% of daily ATR
   if(prevDayRange > dailyATR * 0.5) return;

   double buffer = atr * InpBreakoutBuffer;
   double slDist = atr * InpSLATRMult;
   double tpDist = atr * InpTPATRMult * 1.2; // wider TP for expansion

   if(close1 > prevDayHigh + buffer)
   {
      if(OpenBuy(slDist, tpDist, "S3:NR Buy"))
      {
         stratState[2].triggered = true;
         Print(StringFormat("S3: BUY - Narrow range expansion | Range: %.2f ATR: %.2f", prevDayRange, dailyATR));
      }
   }
   else if(close1 < prevDayLow - buffer)
   {
      if(OpenSell(slDist, tpDist, "S3:NR Sell"))
      {
         stratState[2].triggered = true;
         Print(StringFormat("S3: SELL - Narrow range expansion | Range: %.2f ATR: %.2f", prevDayRange, dailyATR));
      }
   }
}

//+------------------------------------------------------------------+
//| S4: Asian Session Range Breakout                                 |
//+------------------------------------------------------------------+
void Strategy4_AsianBreak(double atr, double close1, double close2)
{
   if(!InpS4_AsianBreak || stratState[3].triggered) return;
   if(asianHigh <= 0 || asianLow <= 0 || asianHigh <= asianLow) return;

   MqlDateTime dt;
   TimeCurrent(dt);
   //--- Only trigger after Asian session ends
   if(dt.hour < InpAsianEnd) return;

   double buffer = atr * InpBreakoutBuffer * 0.5; // tighter for Asian
   double slDist = atr * InpSLATRMult;
   double tpDist = atr * InpTPATRMult;

   if(close1 > asianHigh + buffer && close2 <= asianHigh + buffer)
   {
      if(OpenBuy(slDist, tpDist, "S4:Asian Buy"))
      {
         stratState[3].triggered = true;
         Print(StringFormat("S4: BUY - Asian high %.2f broken", asianHigh));
      }
   }
   else if(close1 < asianLow - buffer && close2 >= asianLow - buffer)
   {
      if(OpenSell(slDist, tpDist, "S4:Asian Sell"))
      {
         stratState[3].triggered = true;
         Print(StringFormat("S4: SELL - Asian low %.2f broken", asianLow));
      }
   }
}

//+------------------------------------------------------------------+
//| S5: Pullback After Breakout                                      |
//| Price broke a level, pulled back to it, now continuing           |
//+------------------------------------------------------------------+
void Strategy5_PullbackEntry(double atr, double close1, double low1, double high1)
{
   if(!InpS5_PullbackEntry || stratState[4].triggered) return;

   double buffer = atr * InpSRZoneATRMult;
   double slDist = atr * InpSLATRMult;
   double tpDist = atr * InpTPATRMult;

   //--- Check if price is above prev day high but pulled back to retest it
   if(close1 > prevDayHigh && low1 <= prevDayHigh + buffer && low1 >= prevDayHigh - buffer)
   {
      //--- Confirm bounce: close above the level
      if(close1 > prevDayHigh + buffer * 0.5)
      {
         if(OpenBuy(slDist, tpDist, "S5:PB Buy"))
         {
            stratState[4].triggered = true;
            Print(StringFormat("S5: BUY - Pullback to prev high %.2f", prevDayHigh));
         }
      }
   }

   //--- Check pullback to prev day low from below
   if(close1 < prevDayLow && high1 >= prevDayLow - buffer && high1 <= prevDayLow + buffer)
   {
      if(close1 < prevDayLow - buffer * 0.5)
      {
         if(OpenSell(slDist, tpDist, "S5:PB Sell"))
         {
            stratState[4].triggered = true;
            Print(StringFormat("S5: SELL - Pullback to prev low %.2f", prevDayLow));
         }
      }
   }
}

//+------------------------------------------------------------------+
//| S6: Momentum Burst (strong candle + volume)                      |
//+------------------------------------------------------------------+
void Strategy6_MomentumBurst(double atr, double close1, double open1)
{
   if(!InpS6_MomentumBurst || stratState[5].triggered) return;

   double candleSize = MathAbs(close1 - open1);

   //--- Strong candle: body > 1.5x ATR
   if(candleSize < atr * 1.5) return;

   //--- Get tick volume
   long tickVol[];
   ArraySetAsSeries(tickVol, true);
   if(CopyTickVolume(_Symbol, PERIOD_CURRENT, 0, 20, tickVol) < 20) return;

   double avgVol = 0;
   for(int i = 1; i <= 20; i++) avgVol += (double)tickVol[i];
   avgVol /= 20.0;

   //--- Volume must be above average
   if((double)tickVol[1] < avgVol * 1.3) return;

   double slDist = atr * InpSLATRMult;
   double tpDist = atr * InpTPATRMult;

   if(close1 > open1) // bullish momentum
   {
      if(close1 > prevDayHigh) // must be breaking a level
      {
         if(OpenBuy(slDist, tpDist, "S6:Mom Buy"))
         {
            stratState[5].triggered = true;
            Print(StringFormat("S6: BUY - Momentum burst | Candle: %.2f ATR: %.2f Vol: %.0f/%.0f",
                  candleSize, atr, (double)tickVol[1], avgVol));
         }
      }
   }
   else // bearish momentum
   {
      if(close1 < prevDayLow)
      {
         if(OpenSell(slDist, tpDist, "S6:Mom Sell"))
         {
            stratState[5].triggered = true;
            Print(StringFormat("S6: SELL - Momentum burst | Candle: %.2f ATR: %.2f", candleSize, atr));
         }
      }
   }
}

//+------------------------------------------------------------------+
//| S7: Weekly Level Breakout                                        |
//+------------------------------------------------------------------+
void Strategy7_WeeklyLevel(double atr, double close1, double close2)
{
   if(!InpS7_WeeklyLevel || stratState[6].triggered) return;
   if(weeklyHigh <= 0 || weeklyLow <= 0) return;

   double buffer = atr * InpBreakoutBuffer;
   double slDist = atr * InpSLATRMult * 1.3; // wider SL for weekly
   double tpDist = atr * InpTPATRMult * 1.5;  // wider TP for weekly

   if(close1 > weeklyHigh + buffer && close2 <= weeklyHigh + buffer)
   {
      if(OpenBuy(slDist, tpDist, "S7:WkHi Buy"))
      {
         stratState[6].triggered = true;
         Print(StringFormat("S7: BUY - Weekly high %.2f broken", weeklyHigh));
      }
   }
   else if(close1 < weeklyLow - buffer && close2 >= weeklyLow - buffer)
   {
      if(OpenSell(slDist, tpDist, "S7:WkLo Sell"))
      {
         stratState[6].triggered = true;
         Print(StringFormat("S7: SELL - Weekly low %.2f broken", weeklyLow));
      }
   }
}

//+------------------------------------------------------------------+
//| Trailing stop management                                         |
//+------------------------------------------------------------------+
void ManageTrailing(double atrVal)
{
   if(!InpUseTrailing || atrVal <= 0) return;
   double trailDist = atrVal * InpTrailATRMult;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;

      ulong ticket = PositionGetInteger(POSITION_TICKET);
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double posSL = PositionGetDouble(POSITION_SL);
      double posTP = PositionGetDouble(POSITION_TP);
      ENUM_POSITION_TYPE posType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);

      if(posType == POSITION_TYPE_BUY)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         double profit1R = MathAbs(openPrice - posSL);

         if(InpBreakEvenOn1R && profit1R > 0 && bid >= openPrice + profit1R && posSL < openPrice)
         {
            double beSL = NormalizeDouble(openPrice + SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) * _Point, _Digits);
            trade.PositionModify(ticket, beSL, posTP);
         }

         double newSL = NormalizeDouble(bid - trailDist, _Digits);
         if(newSL > posSL && newSL < bid)
            trade.PositionModify(ticket, newSL, posTP);
      }
      else if(posType == POSITION_TYPE_SELL)
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         double profit1R = MathAbs(posSL - openPrice);

         if(InpBreakEvenOn1R && profit1R > 0 && ask <= openPrice - profit1R && posSL > openPrice)
         {
            double beSL = NormalizeDouble(openPrice - SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) * _Point, _Digits);
            trade.PositionModify(ticket, beSL, posTP);
         }

         double newSL = NormalizeDouble(ask + trailDist, _Digits);
         if(newSL < posSL && newSL > ask)
            trade.PositionModify(ticket, newSL, posTP);
      }
   }
}

//+------------------------------------------------------------------+
//| Close all positions                                              |
//+------------------------------------------------------------------+
void CloseAll(string reason)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
      {
         ulong ticket = PositionGetInteger(POSITION_TICKET);
         trade.PositionClose(ticket);
      }
   }
   Print("CLOSED ALL: " + reason);
}

//+------------------------------------------------------------------+
//| Draw levels on chart                                             |
//+------------------------------------------------------------------+
void DrawLevels()
{
   if(!InpDrawLevels) return;
   ObjectsDeleteAll(0, "GBE_LVL_");

   //--- Previous day high/low
   if(prevDayHigh > 0)
   {
      string name = "GBE_LVL_PDH";
      if(ObjectFind(0, name) >= 0) ObjectDelete(0, name);
      ObjectCreate(0, name, OBJ_HLINE, 0, 0, prevDayHigh);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrOrangeRed);
      ObjectSetInteger(0, name, OBJPROP_STYLE, STYLE_DASH);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
   }
   if(prevDayLow > 0)
   {
      string name = "GBE_LVL_PDL";
      if(ObjectFind(0, name) >= 0) ObjectDelete(0, name);
      ObjectCreate(0, name, OBJ_HLINE, 0, 0, prevDayLow);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrDodgerBlue);
      ObjectSetInteger(0, name, OBJPROP_STYLE, STYLE_DASH);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
   }

   //--- Asian range
   if(asianHigh > 0 && asianLow > 0)
   {
      string name1 = "GBE_LVL_AH";
      string name2 = "GBE_LVL_AL";
      if(ObjectFind(0, name1) >= 0) ObjectDelete(0, name1);
      if(ObjectFind(0, name2) >= 0) ObjectDelete(0, name2);
      ObjectCreate(0, name1, OBJ_HLINE, 0, 0, asianHigh);
      ObjectCreate(0, name2, OBJ_HLINE, 0, 0, asianLow);
      ObjectSetInteger(0, name1, OBJPROP_COLOR, clrGold);
      ObjectSetInteger(0, name2, OBJPROP_COLOR, clrGold);
      ObjectSetInteger(0, name1, OBJPROP_STYLE, STYLE_DOT);
      ObjectSetInteger(0, name2, OBJPROP_STYLE, STYLE_DOT);
      ObjectSetInteger(0, name1, OBJPROP_BACK, true);
      ObjectSetInteger(0, name2, OBJPROP_BACK, true);
   }
}

//+------------------------------------------------------------------+
//| Dashboard                                                        |
//+------------------------------------------------------------------+
void DashLabel(string name, int x, int y, string text, color clr)
{
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 9);
      ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
   }
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
}

void UpdateDashboard(double bid, double atrVal, double ddPct)
{
   if(!InpShowDashboard) return;

   string bgName = "GBE_DASH_BG";
   if(ObjectFind(0, bgName) < 0)
   {
      ObjectCreate(0, bgName, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, bgName, OBJPROP_XDISTANCE, 10);
      ObjectSetInteger(0, bgName, OBJPROP_YDISTANCE, 30);
      ObjectSetInteger(0, bgName, OBJPROP_XSIZE, 330);
      ObjectSetInteger(0, bgName, OBJPROP_YSIZE, 360);
      ObjectSetInteger(0, bgName, OBJPROP_BGCOLOR, C'15,15,25');
      ObjectSetInteger(0, bgName, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, bgName, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, bgName, OBJPROP_COLOR, clrGold);
   }

   int row = 0, x = 15, y = 35, lineH = 18;

   DashLabel("GBE_D01", x, y + lineH * row++, "=== GOLD BREAKOUT EA ===", clrGold);

   DashLabel("GBE_D02", x, y + lineH * row++,
             StringFormat("Price: %.2f  ATR: %.2f", bid, atrVal), clrWhite);

   DashLabel("GBE_D03", x, y + lineH * row++,
             StringFormat("PDH: %.2f  PDL: %.2f", prevDayHigh, prevDayLow), clrSilver);

   DashLabel("GBE_D04", x, y + lineH * row++,
             StringFormat("Asian: %.2f - %.2f", asianLow, asianHigh), clrGold);

   DashLabel("GBE_D05", x, y + lineH * row++,
             StringFormat("Weekly: %.2f - %.2f", weeklyLow, weeklyHigh), clrSilver);

   DashLabel("GBE_D06", x, y + lineH * row++,
             StringFormat("Trades: %d/%d  RSI: %.1f", CountTrades(), InpMaxTotalTrades, GetRSI()), clrWhite);

   DashLabel("GBE_D07", x, y + lineH * row++,
             StringFormat("DD: %.1f%%/%.0f%%", ddPct, InpMaxDrawdownPct),
             ddPct >= InpMaxDrawdownPct * 0.7 ? clrRed : clrWhite);

   //--- Strategy status
   string s1 = InpS1_HighBreakout  ? (stratState[0].triggered ? "DONE" : "READY") : "OFF";
   string s2 = InpS2_LowBreakout   ? (stratState[1].triggered ? "DONE" : "READY") : "OFF";
   string s3 = InpS3_RangeBreakout ? (stratState[2].triggered ? "DONE" : "READY") : "OFF";
   string s4 = InpS4_AsianBreak    ? (stratState[3].triggered ? "DONE" : "READY") : "OFF";
   string s5 = InpS5_PullbackEntry ? (stratState[4].triggered ? "DONE" : "READY") : "OFF";
   string s6 = InpS6_MomentumBurst ? (stratState[5].triggered ? "DONE" : "READY") : "OFF";
   string s7 = InpS7_WeeklyLevel   ? (stratState[6].triggered ? "DONE" : "READY") : "OFF";

   DashLabel("GBE_D08", x, y + lineH * row++,
             StringFormat("S1:PDH[%s] S2:PDL[%s]", s1, s2),
             clrLime);
   DashLabel("GBE_D09", x, y + lineH * row++,
             StringFormat("S3:NR[%s] S4:Asia[%s]", s3, s4),
             clrLime);
   DashLabel("GBE_D10", x, y + lineH * row++,
             StringFormat("S5:PB[%s] S6:Mom[%s]", s5, s6),
             clrLime);
   DashLabel("GBE_D11", x, y + lineH * row++,
             StringFormat("S7:Wk[%s]", s7),
             clrLime);

   DashLabel("GBE_D12", x, y + lineH * row++,
             StringFormat("Risk: %.1f%%  SL: %.1fxATR  TP: %.1fxATR",
                InpRiskPct, InpSLATRMult, InpTPATRMult), clrGray);

   DashLabel("GBE_D13", x, y + lineH * row++,
             StringFormat("Trail: %.1fxATR  BE@1R: %s",
                InpTrailATRMult, InpBreakEvenOn1R ? "ON" : "OFF"), clrGray);

   DashLabel("GBE_D14", x, y + lineH * row++,
             StringFormat("Hours: %d-%d  No Grid/Mart", InpTradeStartHour, InpTradeEndHour), clrGray);

   ChartRedraw();
}

//+------------------------------------------------------------------+
void OnTick()
{
   double atrVal = GetATR();
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);

   if(equity > peakEquity) peakEquity = equity;
   double ddPct = (peakEquity > 0) ? ((peakEquity - equity) / peakEquity) * 100.0 : 0;

   //--- Hard drawdown stop
   if(ddPct >= InpMaxDrawdownPct && CountTrades() > 0)
   {
      CloseAll(StringFormat("DRAWDOWN %.1f%%", ddPct));
      peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      return;
   }

   //--- Trailing stop every tick
   if(InpUseTrailing)
      ManageTrailing(atrVal);

   //--- New bar only for signals
   static datetime lastBarTime = 0;
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(currentBarTime == lastBarTime)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      UpdateDashboard(bid, atrVal, ddPct);
      return;
   }
   lastBarTime = currentBarTime;

   //--- Daily reset: recalculate levels at start of new day
   datetime dayTime = iTime(_Symbol, PERIOD_D1, 0);
   if(dayTime != lastDayProcessed)
   {
      lastDayProcessed = dayTime;
      for(int i = 0; i < 7; i++) stratState[i].triggered = false;
      CalcDailyLevels();
      CalcWeeklyLevels();
      BuildSRLevels();
      Print(StringFormat("NEW DAY | PDH: %.2f PDL: %.2f Range: %.2f", prevDayHigh, prevDayLow, prevDayRange));
   }

   //--- Update Asian range every bar (builds during Asian session)
   CalcAsianRange();
   DrawLevels();

   //--- Skip if outside trading hours
   if(!IsTradeHour())
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      UpdateDashboard(bid, atrVal, ddPct);
      return;
   }

   //--- Get price data
   double close1 = iClose(_Symbol, PERIOD_CURRENT, 1);
   double close2 = iClose(_Symbol, PERIOD_CURRENT, 2);
   double open1  = iOpen(_Symbol, PERIOD_CURRENT, 1);
   double high1  = iHigh(_Symbol, PERIOD_CURRENT, 1);
   double low1   = iLow(_Symbol, PERIOD_CURRENT, 1);

   //--- Run all 7 strategies
   Strategy1_HighBreakout(atrVal, close1, close2);
   Strategy2_LowBreakout(atrVal, close1, close2);
   Strategy3_RangeBreakout(atrVal, close1);
   Strategy4_AsianBreak(atrVal, close1, close2);
   Strategy5_PullbackEntry(atrVal, close1, low1, high1);
   Strategy6_MomentumBurst(atrVal, close1, open1);
   Strategy7_WeeklyLevel(atrVal, close1, close2);

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   UpdateDashboard(bid, atrVal, ddPct);
}
//+------------------------------------------------------------------+
