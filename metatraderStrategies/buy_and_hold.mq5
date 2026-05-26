//+------------------------------------------------------------------+
//| Sniper Entry/Exit EA with SL & TP - Based on KhanSaab V.02      |
//| Converted from PineScript to MQ5                                 |
//+------------------------------------------------------------------+
#property copyright "KhanSaab - 2026"
#property version   "1.01"
#property strict

#include <Trade\Trade.mqh>

//--- Input parameters
input group "Risk Management"
input double InpATRMultiplier   = 1.5;    // SL ATR Multiplier
input double InpLotSize         = 0.1;    // Lot Size
input int    InpMagicNumber     = 123456; // Magic Number

input group "Indicator Settings"
input int    InpEMAPeriodFast   = 9;      // Fast EMA Period
input int    InpEMAPeriodSlow   = 21;     // Slow EMA Period
input int    InpATRPeriod       = 14;     // ATR Period
input int    InpRSIPeriod       = 14;     // RSI Period
input int    InpADXPeriod       = 14;     // ADX Period
input int    InpVolSMAPeriod    = 20;     // Volume SMA Period
input ENUM_TIMEFRAMES InpRSITimeframe = PERIOD_M5; // RSI Multi-TF Timeframe

input group "Signal Filters"
input int    InpMinScoreBuy     = 57;     // Min Bull Score % to allow BUY (0=disabled)
input int    InpMinScoreSell    = 57;     // Min Bear Score % to allow SELL (0=disabled)
input bool   InpRequireADXTrend = true;   // Require ADX > 25 (trending market)
input bool   InpRequireVolume   = false;  // Require volume > avg for entry

input group "Take Profit Levels"
input bool   InpUseTP1          = true;   // Use TP1 (1R)
input bool   InpUseTP2          = true;   // Use TP2 (2R)
input bool   InpUseTP3          = true;   // Use TP3 (3R)
input bool   InpUseTP4          = false;  // Use TP4 (4R)
input bool   InpUseTP5          = false;  // Use TP5 (5R)

input group "Trailing Stop"
input bool   InpUseTrailingStop = true;   // Enable Trailing Stop
input double InpTrailATRMult    = 1.0;    // Trailing Stop ATR Multiplier
input bool   InpTrailOnTP1      = true;   // Move SL to breakeven on TP1 hit

input group "Dashboard"
input bool   InpShowDashboard   = true;   // Show Dashboard
input int    InpDashX           = 10;     // Dashboard X Position
input int    InpDashY           = 30;     // Dashboard Y Position

//--- Global variables
CTrade trade;
int handleEMAFast, handleEMASlow, handleATR, handleRSI, handleRSI5m;
int handleMACD, handleADX;

int lastSignalState = 0; // 1=buy, -1=sell, 0=none
double entryPrice = 0, slPrice = 0;
double tp1 = 0, tp2 = 0, tp3 = 0, tp4 = 0, tp5 = 0;
bool tp1Hit = false, tp2Hit = false, tp3Hit = false, tp4Hit = false, tp5Hit = false;
bool breakEvenSet = false;

//+------------------------------------------------------------------+
//| Expert initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(10);
   trade.SetTypeFilling(ORDER_FILLING_IOC);

   handleEMAFast = iMA(_Symbol, PERIOD_CURRENT, InpEMAPeriodFast, 0, MODE_EMA, PRICE_CLOSE);
   handleEMASlow = iMA(_Symbol, PERIOD_CURRENT, InpEMAPeriodSlow, 0, MODE_EMA, PRICE_CLOSE);
   handleATR     = iATR(_Symbol, PERIOD_CURRENT, InpATRPeriod);
   handleRSI     = iRSI(_Symbol, PERIOD_CURRENT, InpRSIPeriod, PRICE_CLOSE);
   handleRSI5m   = iRSI(_Symbol, InpRSITimeframe, InpRSIPeriod, PRICE_CLOSE);
   handleMACD    = iMACD(_Symbol, PERIOD_CURRENT, 12, 26, 9, PRICE_CLOSE);
   handleADX     = iADX(_Symbol, PERIOD_CURRENT, InpADXPeriod);

   if(handleEMAFast == INVALID_HANDLE || handleEMASlow == INVALID_HANDLE ||
      handleATR == INVALID_HANDLE || handleRSI == INVALID_HANDLE ||
      handleRSI5m == INVALID_HANDLE || handleMACD == INVALID_HANDLE ||
      handleADX == INVALID_HANDLE)
   {
      Print("Error creating indicator handles");
      return INIT_FAILED;
   }

   if(InpShowDashboard)
      CreateDashboard();

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(handleEMAFast);
   IndicatorRelease(handleEMASlow);
   IndicatorRelease(handleATR);
   IndicatorRelease(handleRSI);
   IndicatorRelease(handleRSI5m);
   IndicatorRelease(handleMACD);
   IndicatorRelease(handleADX);

   ObjectsDeleteAll(0, "SNIPER_");
}

//+------------------------------------------------------------------+
//| Get indicator values                                             |
//+------------------------------------------------------------------+
bool GetIndicatorValues(double &ema9[], double &ema21[], double &atr[],
                        double &rsi[], double &rsi5m[], double &macdMain[],
                        double &macdSignal[], double &adx[])
{
   ArraySetAsSeries(ema9, true);
   ArraySetAsSeries(ema21, true);
   ArraySetAsSeries(atr, true);
   ArraySetAsSeries(rsi, true);
   ArraySetAsSeries(rsi5m, true);
   ArraySetAsSeries(macdMain, true);
   ArraySetAsSeries(macdSignal, true);
   ArraySetAsSeries(adx, true);

   if(CopyBuffer(handleEMAFast, 0, 0, 3, ema9) < 3) return false;
   if(CopyBuffer(handleEMASlow, 0, 0, 3, ema21) < 3) return false;
   if(CopyBuffer(handleATR, 0, 0, 3, atr) < 3) return false;
   if(CopyBuffer(handleRSI, 0, 0, 3, rsi) < 3) return false;
   if(CopyBuffer(handleRSI5m, 0, 0, 3, rsi5m) < 3) return false;
   if(CopyBuffer(handleMACD, 0, 0, 3, macdMain) < 3) return false;
   if(CopyBuffer(handleMACD, 1, 0, 3, macdSignal) < 3) return false;
   if(CopyBuffer(handleADX, 0, 0, 3, adx) < 3) return false;

   return true;
}

//+------------------------------------------------------------------+
//| Get tick volume average using manual calculation                  |
//+------------------------------------------------------------------+
double GetVolAvg(int period)
{
   long volumes[];
   ArraySetAsSeries(volumes, true);
   if(CopyTickVolume(_Symbol, PERIOD_CURRENT, 0, period + 1, volumes) < period + 1)
      return 0;

   double sum = 0;
   for(int i = 1; i <= period; i++)
      sum += (double)volumes[i];

   return sum / (double)period;
}

//+------------------------------------------------------------------+
//| Calculate Bull/Bear scores                                       |
//+------------------------------------------------------------------+
void CalcScores(double close, double open, double ema9, double ema21,
                double rsiVal, double rsi5m, double macdM, double macdS,
                double adxVal, double volume, double volAvg,
                double &bullPct, double &bearPct)
{
   double vwapProxy = (ema9 + ema21) / 2.0;

   //--- Bull score (7 factors)
   double bScore = 0;
   bScore += (close > vwapProxy) ? 1 : 0;
   bScore += (rsiVal > 50) ? 1 : 0;
   bScore += (macdM > macdS) ? 1 : 0;
   bScore += (ema9 > ema21) ? 1 : 0;
   bScore += (adxVal > 25 && close > ema9) ? 1 : 0;
   bScore += (volume > volAvg && close > open) ? 1 : 0;
   bScore += (rsi5m > 50) ? 1 : 0;
   bullPct = (bScore / 7.0) * 100.0;

   //--- Bear score (7 factors)
   double rScore = 0;
   rScore += (close < vwapProxy) ? 1 : 0;
   rScore += (rsiVal < 50) ? 1 : 0;
   rScore += (macdM < macdS) ? 1 : 0;
   rScore += (ema9 < ema21) ? 1 : 0;
   rScore += (adxVal > 25 && close < ema9) ? 1 : 0;
   rScore += (volume > volAvg && close < open) ? 1 : 0;
   rScore += (rsi5m < 50) ? 1 : 0;
   bearPct = (rScore / 7.0) * 100.0;
}

//+------------------------------------------------------------------+
//| Check for EMA crossover/crossunder                               |
//+------------------------------------------------------------------+
bool IsCrossover(double fast1, double slow1, double fast0, double slow0)
{
   return (fast1 <= slow1 && fast0 > slow0);
}

bool IsCrossunder(double fast1, double slow1, double fast0, double slow0)
{
   return (fast1 >= slow1 && fast0 < slow0);
}

//+------------------------------------------------------------------+
//| Count open positions for this EA                                 |
//+------------------------------------------------------------------+
int CountPositions(ENUM_POSITION_TYPE type)
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol)
      {
         if(PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
         {
            if(PositionGetInteger(POSITION_TYPE) == type)
               count++;
         }
      }
   }
   return count;
}

//+------------------------------------------------------------------+
//| Close all positions of a given type                              |
//+------------------------------------------------------------------+
void ClosePositions(ENUM_POSITION_TYPE type)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol)
      {
         if(PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
         {
            if(PositionGetInteger(POSITION_TYPE) == type)
            {
               ulong ticket = PositionGetInteger(POSITION_TICKET);
               trade.PositionClose(ticket);
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Manage trailing stop for open positions                          |
//+------------------------------------------------------------------+
void ManageTrailingStop(double atrVal)
{
   if(!InpUseTrailingStop) return;

   double trailDist = atrVal * InpTrailATRMult;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;

      ulong ticket = PositionGetInteger(POSITION_TICKET);
      double posOpenPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double posSL = PositionGetDouble(POSITION_SL);
      double posTP = PositionGetDouble(POSITION_TP);
      ENUM_POSITION_TYPE posType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);

      if(posType == POSITION_TYPE_BUY)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

         //--- Move SL to breakeven when TP1 is hit
         if(InpTrailOnTP1 && tp1Hit && !breakEvenSet)
         {
            double beSL = NormalizeDouble(posOpenPrice + SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) * _Point, _Digits);
            if(beSL > posSL)
            {
               trade.PositionModify(ticket, beSL, posTP);
               breakEvenSet = true;
               Print(StringFormat("Trailing: BUY moved SL to breakeven %.5f", beSL));
            }
         }

         //--- Trail SL behind price
         double newSL = NormalizeDouble(bid - trailDist, _Digits);
         if(newSL > posSL && newSL < bid)
         {
            trade.PositionModify(ticket, newSL, posTP);
         }
      }
      else if(posType == POSITION_TYPE_SELL)
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

         //--- Move SL to breakeven when TP1 is hit
         if(InpTrailOnTP1 && tp1Hit && !breakEvenSet)
         {
            double beSL = NormalizeDouble(posOpenPrice - SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) * _Point, _Digits);
            if(beSL < posSL || posSL == 0)
            {
               trade.PositionModify(ticket, beSL, posTP);
               breakEvenSet = true;
               Print(StringFormat("Trailing: SELL moved SL to breakeven %.5f", beSL));
            }
         }

         //--- Trail SL behind price
         double newSL = NormalizeDouble(ask + trailDist, _Digits);
         if((newSL < posSL || posSL == 0) && newSL > ask)
         {
            trade.PositionModify(ticket, newSL, posTP);
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Draw TP/SL lines on chart                                        |
//+------------------------------------------------------------------+
void DrawTradeLines(bool isBuy)
{
   ObjectsDeleteAll(0, "SNIPER_LINE_");

   CreateHLine("SNIPER_LINE_ENTRY", entryPrice, clrDodgerBlue, STYLE_SOLID, 2);
   CreateHLine("SNIPER_LINE_SL", slPrice, clrRed, STYLE_SOLID, 2);

   if(InpUseTP1) CreateHLine("SNIPER_LINE_TP1", tp1, clrLime, STYLE_DASH, 1);
   if(InpUseTP2) CreateHLine("SNIPER_LINE_TP2", tp2, clrLime, STYLE_DASH, 1);
   if(InpUseTP3) CreateHLine("SNIPER_LINE_TP3", tp3, clrLime, STYLE_DASH, 1);
   if(InpUseTP4) CreateHLine("SNIPER_LINE_TP4", tp4, clrDarkGreen, STYLE_DASH, 2);
   if(InpUseTP5) CreateHLine("SNIPER_LINE_TP5", tp5, clrDarkGreen, STYLE_DASH, 3);
}

//+------------------------------------------------------------------+
//| Create horizontal line helper                                    |
//+------------------------------------------------------------------+
void CreateHLine(string name, double price, color clr, ENUM_LINE_STYLE style, int width)
{
   if(ObjectFind(0, name) >= 0)
      ObjectDelete(0, name);

   ObjectCreate(0, name, OBJ_HLINE, 0, 0, price);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_STYLE, style);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, width);
   ObjectSetInteger(0, name, OBJPROP_BACK, true);
}

//+------------------------------------------------------------------+
//| Create Dashboard                                                 |
//+------------------------------------------------------------------+
void CreateDashboard()
{
   string name = "SNIPER_DASH_BG";
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, InpDashX);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, InpDashY);
      ObjectSetInteger(0, name, OBJPROP_XSIZE, 260);
      ObjectSetInteger(0, name, OBJPROP_YSIZE, 380);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, clrLemonChiffon);
      ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrGray);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
   }
}

//+------------------------------------------------------------------+
//| Update Dashboard with current values                             |
//+------------------------------------------------------------------+
void UpdateDashboard(double bullPct, double bearPct, string biasText,
                     double ema9, double ema21, double rsiVal, double rsi5m,
                     double macdM, double macdS, double adxVal, double atrVal,
                     double volume, double volAvg, double close)
{
   if(!InpShowDashboard) return;

   int row = 0;
   int x = InpDashX + 5;
   int y = InpDashY + 5;
   int lineH = 20;

   DashLabel("SNIPER_DASH_01", x, y + lineH * row++,
             StringFormat("BULL SCORE: %.0f%%", bullPct),
             bullPct >= 50 ? clrGreen : clrGray);

   DashLabel("SNIPER_DASH_02", x, y + lineH * row++,
             StringFormat("BEAR SCORE: %.0f%%", bearPct),
             bearPct >= 50 ? clrRed : clrGray);

   DashLabel("SNIPER_DASH_03", x, y + lineH * row++,
             "BIAS: " + biasText,
             StringFind(biasText, "BULL") >= 0 ? clrGreen : clrRed);

   DashLabel("SNIPER_DASH_04", x, y + lineH * row++,
             StringFormat("RSI(14): %.1f", rsiVal),
             rsiVal > 50 ? clrGreen : clrRed);

   DashLabel("SNIPER_DASH_05", x, y + lineH * row++,
             "MACD: " + (macdM > macdS ? "BULL" : "BEAR"),
             macdM > macdS ? clrGreen : clrRed);

   DashLabel("SNIPER_DASH_06", x, y + lineH * row++,
             StringFormat("ADX: %.1f", adxVal),
             adxVal > 25 ? clrGreen : clrGray);

   DashLabel("SNIPER_DASH_07", x, y + lineH * row++,
             "EMA Cross: " + (ema9 > ema21 ? "BULL" : "BEAR"),
             ema9 > ema21 ? clrGreen : clrRed);

   DashLabel("SNIPER_DASH_08", x, y + lineH * row++,
             StringFormat("ATR(14): %.5f", atrVal),
             clrBlack);

   DashLabel("SNIPER_DASH_09", x, y + lineH * row++,
             "Volume: " + (volume > volAvg ? "HIGH" : "LOW"),
             volume > volAvg ? clrGreen : clrGray);

   DashLabel("SNIPER_DASH_10", x, y + lineH * row++,
             StringFormat("5m RSI: %.1f", rsi5m),
             rsi5m > 50 ? clrGreen : clrRed);

   DashLabel("SNIPER_DASH_11", x, y + lineH * row++,
             "Trend Str: " + (adxVal > 25 ? "STRONG" : "WEAK"),
             adxVal > 25 ? clrGreen : clrRed);

   DashLabel("SNIPER_DASH_12", x, y + lineH * row++,
             StringFormat("Entry: %.5f", entryPrice),
             clrDodgerBlue);

   DashLabel("SNIPER_DASH_13", x, y + lineH * row++,
             StringFormat("SL: %.5f", slPrice),
             clrRed);

   string tpStatus = "";
   if(tp1Hit) tpStatus += "TP1 ";
   if(tp2Hit) tpStatus += "TP2 ";
   if(tp3Hit) tpStatus += "TP3 ";
   if(tp4Hit) tpStatus += "TP4 ";
   if(tp5Hit) tpStatus += "TP5 ";
   if(tpStatus == "") tpStatus = "NONE";

   DashLabel("SNIPER_DASH_14", x, y + lineH * row++,
             "TPs Hit: " + tpStatus,
             clrDarkGreen);

   DashLabel("SNIPER_DASH_15", x, y + lineH * row++,
             "Signal: " + (lastSignalState == 1 ? "LONG" : lastSignalState == -1 ? "SHORT" : "WAIT"),
             lastSignalState == 1 ? clrGreen : lastSignalState == -1 ? clrRed : clrGray);

   DashLabel("SNIPER_DASH_16", x, y + lineH * row++,
             StringFormat("Min Score: B%d%% S%d%%", InpMinScoreBuy, InpMinScoreSell),
             clrNavy);

   DashLabel("SNIPER_DASH_17", x, y + lineH * row++,
             "Trail: " + (InpUseTrailingStop ? "ON" : "OFF") + (breakEvenSet ? " [BE]" : ""),
             InpUseTrailingStop ? clrGreen : clrGray);

   DashLabel("SNIPER_DASH_18", x, y + lineH * row++,
             "Sniper Mode: KHANSAAB V.02",
             clrBlue);

   ChartRedraw();
}

//+------------------------------------------------------------------+
//| Dashboard label helper                                           |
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

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   //--- Only process on new bar
   static datetime lastBarTime = 0;
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   bool isNewBar = (currentBarTime != lastBarTime);
   if(isNewBar)
      lastBarTime = currentBarTime;

   //--- Get indicator values
   double ema9[], ema21[], atr[], rsi[], rsi5m[];
   double macdMain[], macdSignal[], adx[];

   if(!GetIndicatorValues(ema9, ema21, atr, rsi, rsi5m, macdMain, macdSignal, adx))
   {
      Print("Failed to get indicator values");
      return;
   }

   //--- Trailing stop runs every tick for responsiveness
   if(InpUseTrailingStop && lastSignalState != 0)
      ManageTrailingStop(atr[0]);

   //--- Everything else only on new bar
   if(!isNewBar) return;

   //--- Get price data (confirmed bar)
   double close = iClose(_Symbol, PERIOD_CURRENT, 1);
   double open  = iOpen(_Symbol, PERIOD_CURRENT, 1);
   double high  = iHigh(_Symbol, PERIOD_CURRENT, 1);
   double low   = iLow(_Symbol, PERIOD_CURRENT, 1);

   //--- Get tick volume properly
   long tickVol[];
   ArraySetAsSeries(tickVol, true);
   double volume = 0;
   if(CopyTickVolume(_Symbol, PERIOD_CURRENT, 0, 2, tickVol) >= 2)
      volume = (double)tickVol[1];

   //--- Get volume average
   double volAvg = GetVolAvg(InpVolSMAPeriod);

   //--- Calculate scores
   double bullPct = 0, bearPct = 0;
   CalcScores(close, open, ema9[1], ema21[1], rsi[1], rsi5m[1],
              macdMain[1], macdSignal[1], adx[1], volume, volAvg,
              bullPct, bearPct);

   //--- Determine bias
   string biasText;
   if((bullPct - bearPct) >= 40)
      biasText = "STRONG BULL";
   else if((bearPct - bullPct) >= 40)
      biasText = "STRONG BEAR";
   else if(bullPct > bearPct)
      biasText = "MILD BULL";
   else
      biasText = "MILD BEAR";

   //--- Check EMA crossover signals (using bar[2] vs bar[1] for confirmed cross)
   bool buyCond  = IsCrossover(ema9[2], ema21[2], ema9[1], ema21[1]);
   bool sellCond = IsCrossunder(ema9[2], ema21[2], ema9[1], ema21[1]);
   bool triggerBuy  = buyCond && lastSignalState <= 0;
   bool triggerSell = sellCond && lastSignalState >= 0;

   //--- Apply score filter: only trade when confluence is high enough
   if(triggerBuy && InpMinScoreBuy > 0 && bullPct < InpMinScoreBuy)
   {
      Print(StringFormat("BUY signal filtered: bullPct=%.0f%% < min=%d%%", bullPct, InpMinScoreBuy));
      triggerBuy = false;
   }
   if(triggerSell && InpMinScoreSell > 0 && bearPct < InpMinScoreSell)
   {
      Print(StringFormat("SELL signal filtered: bearPct=%.0f%% < min=%d%%", bearPct, InpMinScoreSell));
      triggerSell = false;
   }

   //--- Apply ADX trend filter
   if(InpRequireADXTrend && adx[1] <= 25)
   {
      if(triggerBuy)  { Print(StringFormat("BUY filtered: ADX=%.1f <= 25 (no trend)", adx[1])); triggerBuy = false; }
      if(triggerSell) { Print(StringFormat("SELL filtered: ADX=%.1f <= 25 (no trend)", adx[1])); triggerSell = false; }
   }

   //--- Apply volume filter
   if(InpRequireVolume && volume <= volAvg)
   {
      if(triggerBuy)  { Print("BUY filtered: volume below average"); triggerBuy = false; }
      if(triggerSell) { Print("SELL filtered: volume below average"); triggerSell = false; }
   }

   //--- Signal and trade execution
   if(triggerBuy || triggerSell)
   {
      double risk = atr[1] * InpATRMultiplier;
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

      if(triggerBuy)
      {
         //--- Close any existing sell positions
         ClosePositions(POSITION_TYPE_SELL);

         lastSignalState = 1;
         entryPrice = ask;
         slPrice = entryPrice - risk;
         tp1 = entryPrice + risk;
         tp2 = entryPrice + (risk * 2);
         tp3 = entryPrice + (risk * 3);
         tp4 = entryPrice + (risk * 4);
         tp5 = entryPrice + (risk * 5);

         //--- Determine highest enabled TP for the order
         double orderTP = 0;
         if(InpUseTP5) orderTP = tp5;
         else if(InpUseTP4) orderTP = tp4;
         else if(InpUseTP3) orderTP = tp3;
         else if(InpUseTP2) orderTP = tp2;
         else if(InpUseTP1) orderTP = tp1;

         //--- Normalize prices
         slPrice = NormalizeDouble(slPrice, _Digits);
         orderTP = NormalizeDouble(orderTP, _Digits);

         if(CountPositions(POSITION_TYPE_BUY) == 0)
         {
            if(!trade.Buy(InpLotSize, _Symbol, ask, slPrice, orderTP, "Sniper BUY"))
               Print("Buy order failed: ", GetLastError());
            else
               Print(StringFormat("BUY Signal [Bull:%.0f%%] | Entry: %.5f | SL: %.5f | TP1-5: %.5f / %.5f / %.5f / %.5f / %.5f",
                     bullPct, entryPrice, slPrice, tp1, tp2, tp3, tp4, tp5));
         }
      }
      else // triggerSell
      {
         //--- Close any existing buy positions
         ClosePositions(POSITION_TYPE_BUY);

         lastSignalState = -1;
         entryPrice = bid;
         slPrice = entryPrice + risk;
         tp1 = entryPrice - risk;
         tp2 = entryPrice - (risk * 2);
         tp3 = entryPrice - (risk * 3);
         tp4 = entryPrice - (risk * 4);
         tp5 = entryPrice - (risk * 5);

         double orderTP = 0;
         if(InpUseTP5) orderTP = tp5;
         else if(InpUseTP4) orderTP = tp4;
         else if(InpUseTP3) orderTP = tp3;
         else if(InpUseTP2) orderTP = tp2;
         else if(InpUseTP1) orderTP = tp1;

         slPrice = NormalizeDouble(slPrice, _Digits);
         orderTP = NormalizeDouble(orderTP, _Digits);

         if(CountPositions(POSITION_TYPE_SELL) == 0)
         {
            if(!trade.Sell(InpLotSize, _Symbol, bid, slPrice, orderTP, "Sniper SELL"))
               Print("Sell order failed: ", GetLastError());
            else
               Print(StringFormat("SELL Signal [Bear:%.0f%%] | Entry: %.5f | SL: %.5f | TP1-5: %.5f / %.5f / %.5f / %.5f / %.5f",
                     bearPct, entryPrice, slPrice, tp1, tp2, tp3, tp4, tp5));
         }
      }

      //--- Reset TP hit flags
      tp1Hit = false; tp2Hit = false; tp3Hit = false;
      tp4Hit = false; tp5Hit = false;
      breakEvenSet = false;

      //--- Draw trade lines
      DrawTradeLines(triggerBuy);
   }

   //--- Track TP hits (for dashboard and visual updates)
   if(lastSignalState == 1)
   {
      if(high >= tp1) tp1Hit = true;
      if(high >= tp2) tp2Hit = true;
      if(high >= tp3) tp3Hit = true;
      if(high >= tp4) tp4Hit = true;
      if(high >= tp5) tp5Hit = true;
   }
   else if(lastSignalState == -1)
   {
      if(low <= tp1) tp1Hit = true;
      if(low <= tp2) tp2Hit = true;
      if(low <= tp3) tp3Hit = true;
      if(low <= tp4) tp4Hit = true;
      if(low <= tp5) tp5Hit = true;
   }

   //--- Update TP line colors on hit
   if(tp1Hit) { if(ObjectFind(0, "SNIPER_LINE_TP1") >= 0) ObjectSetInteger(0, "SNIPER_LINE_TP1", OBJPROP_COLOR, clrTurquoise); }
   if(tp2Hit) { if(ObjectFind(0, "SNIPER_LINE_TP2") >= 0) ObjectSetInteger(0, "SNIPER_LINE_TP2", OBJPROP_COLOR, clrTurquoise); }
   if(tp3Hit) { if(ObjectFind(0, "SNIPER_LINE_TP3") >= 0) ObjectSetInteger(0, "SNIPER_LINE_TP3", OBJPROP_COLOR, clrTurquoise); }
   if(tp4Hit) { if(ObjectFind(0, "SNIPER_LINE_TP4") >= 0) ObjectSetInteger(0, "SNIPER_LINE_TP4", OBJPROP_COLOR, clrTurquoise); }
   if(tp5Hit) { if(ObjectFind(0, "SNIPER_LINE_TP5") >= 0) ObjectSetInteger(0, "SNIPER_LINE_TP5", OBJPROP_COLOR, clrTurquoise); }

   //--- Update dashboard
   UpdateDashboard(bullPct, bearPct, biasText, ema9[1], ema21[1], rsi[1], rsi5m[1],
                   macdMain[1], macdSignal[1], adx[1], atr[1], volume, volAvg, close);
}
//+------------------------------------------------------------------+
