//+------------------------------------------------------------------+
//|  RSI MA Filter EA  v4  — Multi-Timeframe                         |
//|                                                                    |
//|  Core fix: RSI runs on a HIGHER timeframe (default M15/H1)       |
//|  so signals are based on meaningful price moves, not M1 noise.   |
//|                                                                    |
//|  Signal  : RSI exits extreme zone on InpRSITimeframe             |
//|  Filter  : EMA(200) on InpMATimeframe — trend direction          |
//|  Sizing  : ATR on current chart — adapts to live volatility      |
//|  Entries : executed on current chart bar open                     |
//+------------------------------------------------------------------+
#property copyright "2026"
#property version   "4.00"

#include <Trade\Trade.mqh>

//--- Inputs: RSI  (signal timeframe — use M15 or H1, NOT M1)
input ENUM_TIMEFRAMES InpRSITimeframe = PERIOD_M15;  // RSI timeframe (signal source)
input int             InpRSIPeriod   = 14;            // RSI period
input int             InpRSILevel    = 70;            // Overbought level (oversold = 100-level)

//--- Inputs: MA trend filter
input ENUM_TIMEFRAMES InpMATimeframe = PERIOD_H1;    // MA timeframe
input int             InpMAPeriod   = 200;            // MA period
input ENUM_MA_METHOD  InpMAMethod   = MODE_EMA;       // MA method

//--- Inputs: ATR sizing (current chart timeframe)
input int    InpATRPeriod = 14;   // ATR period
input double InpATRSLMult = 1.5;  // Stop Loss multiplier
input double InpATRTPMult = 3.0;  // Take Profit multiplier (RR = 1:2)

//--- Inputs: Trade management
input bool   InpCloseOpposite = true;  // Close on opposite RSI exit signal
input double InpLotSize       = 0.1;   // Lot size
input int    InpCooldownBars  = 5;     // Min bars between trades (on RSI timeframe)

//--- Inputs: Session filter (broker UTC+2/+3)
input bool   InpTradeLondon  = true;  // London session  (08:00-17:00)
input bool   InpTradeNewYork = true;  // New York session (14:00-22:00)

//--- Global variables
int     handleRSI;
int     handleMA;
int     handleATR;
double  bufferRSI[];
double  bufferMA[];
double  bufferATR[];
MqlTick currentTick;
CTrade  trade;

// RSI state machine (tracks RSI on the signal timeframe)
enum ENUM_RSI_STATE { RSI_IDLE, RSI_IN_OVERSOLD, RSI_IN_OVERBOUGHT };
ENUM_RSI_STATE rsiState   = RSI_IDLE;
datetime       lastRSIBar = 0;    // last processed RSI-TF bar
int            barsSinceLastTrade = 0;

//+------------------------------------------------------------------+
int OnInit()
{
   if(InpRSIPeriod <= 1) { Alert("RSI period must be > 1"); return INIT_PARAMETERS_INCORRECT; }
   if(InpMAPeriod  <= 1) { Alert("MA period must be > 1");  return INIT_PARAMETERS_INCORRECT; }
   if(InpATRPeriod <= 1) { Alert("ATR period must be > 1"); return INIT_PARAMETERS_INCORRECT; }
   if(InpRSITimeframe == PERIOD_CURRENT && _Period == PERIOD_M1)
   {
      Alert("Do not use M1 as RSI timeframe — set InpRSITimeframe to M15 or higher");
      return INIT_PARAMETERS_INCORRECT;
   }

   trade.SetExpertMagicNumber(112233);

   // RSI on the signal timeframe
   handleRSI = iRSI(_Symbol, InpRSITimeframe, InpRSIPeriod, PRICE_CLOSE);
   // MA on the trend timeframe
   handleMA  = iMA (_Symbol, InpMATimeframe, InpMAPeriod, 0, InpMAMethod, PRICE_CLOSE);
   // ATR on the current (execution) timeframe
   handleATR = iATR(_Symbol, PERIOD_CURRENT, InpATRPeriod);

   if(handleRSI == INVALID_HANDLE || handleMA == INVALID_HANDLE || handleATR == INVALID_HANDLE)
   {
      Alert("Failed to create indicator handle(s)");
      return INIT_FAILED;
   }

   ArraySetAsSeries(bufferRSI, true);
   ArraySetAsSeries(bufferMA,  true);
   ArraySetAsSeries(bufferATR, true);

   rsiState = RSI_IDLE;
   barsSinceLastTrade = InpCooldownBars; // allow immediate first trade

   PrintFormat("RSI MA EA v4 | RSI(%s,%d) OB=%d OS=%d | MA(%s,EMA%d) | ATR(%d) SL=%.1fx TP=%.1fx",
               EnumToString(InpRSITimeframe), InpRSIPeriod, InpRSILevel, 100-InpRSILevel,
               EnumToString(InpMATimeframe), InpMAPeriod,
               InpATRPeriod, InpATRSLMult, InpATRTPMult);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(handleRSI);
   IndicatorRelease(handleMA);
   IndicatorRelease(handleATR);
}

//+------------------------------------------------------------------+
void OnTick()
{
   // Process on each new RSI-timeframe bar (not every M1 tick)
   datetime rsiBarTime = iTime(_Symbol, InpRSITimeframe, 0);
   bool newRSIBar = (rsiBarTime != lastRSIBar);
   if(newRSIBar) { lastRSIBar = rsiBarTime; barsSinceLastTrade++; }

   // We still only act on current-chart bar opens for clean execution
   if(!IsNewBarOpen()) return;
   if(!SymbolInfoTick(_Symbol, currentTick)) return;

   // Read confirmed closed bars from RSI timeframe (shift=1)
   if(CopyBuffer(handleRSI, 0, 1, 2, bufferRSI) != 2) return;
   if(CopyBuffer(handleMA,  0, 1, 1, bufferMA)  != 1) return;
   if(CopyBuffer(handleATR, 0, 1, 1, bufferATR) != 1) return;

   double rsi  = bufferRSI[0];   // last closed RSI-TF bar
   double ma   = bufferMA[0];    // last closed MA-TF bar
   double atr  = bufferATR[0];   // last closed current-TF ATR
   int    oversold = 100 - InpRSILevel;

   // --- RSI state machine (updated on every new RSI-TF bar) ---
   if(newRSIBar)
   {
      if(rsi >= InpRSILevel && rsiState == RSI_IDLE)   rsiState = RSI_IN_OVERBOUGHT;
      if(rsi <= oversold    && rsiState == RSI_IDLE)   rsiState = RSI_IN_OVERSOLD;
   }

   // Exit signals: RSI leaves the extreme zone it entered
   bool buySignal  = (rsiState == RSI_IN_OVERSOLD   && rsi > oversold);
   bool sellSignal = (rsiState == RSI_IN_OVERBOUGHT && rsi < InpRSILevel);

   if(buySignal || sellSignal) rsiState = RSI_IDLE;

   // --- Close on opposite signal (always, even outside session) ---
   if(InpCloseOpposite)
   {
      if(sellSignal) ClosePositions(POSITION_TYPE_BUY);
      if(buySignal)  ClosePositions(POSITION_TYPE_SELL);
   }

   if(!IsActiveSession()) return;
   if(CountOpenPositions() > 0) return;
   if(barsSinceLastTrade < InpCooldownBars) return;

   // MA trend filter: simple above/below
   bool uptrend   = (currentTick.ask > ma);
   bool downtrend = (currentTick.bid < ma);

   // --- Buy: RSI exits oversold on signal TF + price in uptrend ---
   if(buySignal && uptrend)
   {
      double sl = NormalizeDouble(currentTick.ask - atr * InpATRSLMult, _Digits);
      double tp = NormalizeDouble(currentTick.ask + atr * InpATRTPMult, _Digits);
      if(trade.Buy(InpLotSize, _Symbol, currentTick.ask, sl, tp, "RSI-MA-v4-Buy"))
         barsSinceLastTrade = 0;
   }

   // --- Sell: RSI exits overbought on signal TF + price in downtrend ---
   if(sellSignal && downtrend)
   {
      double sl = NormalizeDouble(currentTick.bid + atr * InpATRSLMult, _Digits);
      double tp = NormalizeDouble(currentTick.bid - atr * InpATRTPMult, _Digits);
      if(trade.Sell(InpLotSize, _Symbol, currentTick.bid, sl, tp, "RSI-MA-v4-Sell"))
         barsSinceLastTrade = 0;
   }
}

//+------------------------------------------------------------------+
bool IsNewBarOpen()
{
   static datetime prevTime = 0;
   datetime curTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(prevTime != curTime) { prevTime = curTime; return true; }
   return false;
}

//+------------------------------------------------------------------+
bool IsActiveSession()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   int h = dt.hour;
   bool london  = InpTradeLondon  && (h >= 8  && h < 17);
   bool newyork = InpTradeNewYork && (h >= 14 && h < 22);
   return (london || newyork);
}

//+------------------------------------------------------------------+
int CountOpenPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket)
         && PositionGetString(POSITION_SYMBOL) == _Symbol
         && PositionGetInteger(POSITION_MAGIC) == 112233)
         count++;
   }
   return count;
}

//+------------------------------------------------------------------+
void ClosePositions(ENUM_POSITION_TYPE posType)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket)
         && PositionGetString(POSITION_SYMBOL) == _Symbol
         && PositionGetInteger(POSITION_MAGIC) == 112233
         && (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == posType)
         trade.PositionClose(ticket);
   }
}
//+------------------------------------------------------------------+
