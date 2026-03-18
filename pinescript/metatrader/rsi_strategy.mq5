//+------------------------------------------------------------------+
//|  RSI MA Filter EA                                                 |
//|                                                                    |
//|  Strategy:                                                         |
//|  1. Signal: RSI crosses into overbought/oversold zone             |
//|     - RSI crosses above level → Sell signal                       |
//|     - RSI crosses below level → Buy signal                        |
//|  2. Filter: Simple Moving Average on a configurable timeframe     |
//|     - Only Buy  when Ask price > MA value                         |
//|     - Only Sell when Bid price < MA value                         |
//|  3. Trades opened on bar-open ticks only (open-price mode)        |
//|  4. Exit: fixed SL/TP in points, or on opposite RSI signal        |
//+------------------------------------------------------------------+
#property copyright "2025"
#property version   "1.00"

#include <Trade\Trade.mqh>

//--- Inputs: RSI
input int    InpRSIPeriod     = 14;    // RSI period
input int    InpRSILevel      = 70;    // RSI overbought level (oversold = 100-level, e.g. 30)

//--- Inputs: Moving Average filter
input int              InpMAPeriod    = 21;           // Moving average period
input ENUM_TIMEFRAMES  InpMATimeframe = PERIOD_H1;    // Moving average timeframe

//--- Inputs: Trade management
input int    InpStopLoss      = 100;   // Stop loss in points (0 = disabled)
input int    InpTakeProfit    = 100;   // Take profit in points (0 = disabled)
input bool   InpCloseOpposite = true;  // Close trade on opposite RSI signal
input double InpLotSize       = 0.1;   // Lot size

//--- Global variables
int      handleRSI;
int      handleMA;
double   bufferRSI[];
double   bufferMA[];
MqlTick  currentTick;
CTrade   trade;

//+------------------------------------------------------------------+
int OnInit()
{
   // Validate inputs
   if(InpRSIPeriod <= 1)
   {
      Alert("RSI period must be greater than 1");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpMAPeriod <= 1)
   {
      Alert("MA period must be greater than 1");
      return INIT_PARAMETERS_INCORRECT;
   }

   trade.SetExpertMagicNumber(112233);

   // Create indicator handles
   handleRSI = iRSI(_Symbol, PERIOD_CURRENT, InpRSIPeriod, PRICE_OPEN);
   if(handleRSI == INVALID_HANDLE)
   {
      Alert("Failed to create indicator handle: RSI");
      return INIT_FAILED;
   }

   handleMA = iMA(_Symbol, InpMATimeframe, InpMAPeriod, 0, MODE_SMA, PRICE_OPEN);
   if(handleMA == INVALID_HANDLE)
   {
      Alert("Failed to create indicator handle: MA");
      return INIT_FAILED;
   }

   ArraySetAsSeries(bufferRSI, true);
   ArraySetAsSeries(bufferMA,  true);

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(handleRSI);
   IndicatorRelease(handleMA);
}

//+------------------------------------------------------------------+
void OnTick()
{
   // Only act on bar-open ticks
   if(!IsNewBarOpen()) return;

   // Get latest tick prices
   if(!SymbolInfoTick(_Symbol, currentTick)) return;

   // Read from shift=1 so [0]=last closed bar, [1]=bar before that (confirmed values only)
   if(CopyBuffer(handleRSI, 0, 1, 3, bufferRSI) != 3)
   {
      Print("Failed to get RSI values");
      return;
   }

   // MA value of the last closed bar
   if(CopyBuffer(handleMA, 0, 1, 1, bufferMA) != 1)
   {
      Print("Failed to get MA value");
      return;
   }

   // Debug print: bufferRSI[0]=last closed bar, bufferRSI[1]=previous bar
   PrintFormat("RSI[prev]=%.2f  RSI[last]=%.2f  MA=%.5f  Ask=%.5f  Bid=%.5f",
               bufferRSI[1], bufferRSI[0], bufferMA[0], currentTick.ask, currentTick.bid);

   int openPositions = CountOpenPositions();

   // Cross detection on last two CLOSED bars: [1]=bar before last, [0]=last closed
   bool rsiBuyCross  = (bufferRSI[1] > (100 - InpRSILevel) && bufferRSI[0] <= (100 - InpRSILevel));
   bool rsiSellCross = (bufferRSI[1] < InpRSILevel          && bufferRSI[0] >= InpRSILevel);

   // --- Close on opposite signal (if enabled) ---
   if(InpCloseOpposite)
   {
      if(rsiSellCross) ClosePositions(POSITION_TYPE_BUY);  // overbought → close longs
      if(rsiBuyCross)  ClosePositions(POSITION_TYPE_SELL); // oversold  → close shorts
   }

   // Recount after possible closes
   openPositions = CountOpenPositions();

   // --- Buy condition ---
   // RSI last closed bar crossed below oversold AND current Ask is above MA
   if(rsiBuyCross && currentTick.ask > bufferMA[0] && openPositions == 0)
   {
      double sl = InpStopLoss   > 0 ? NormalizeDouble(currentTick.ask - InpStopLoss   * _Point, _Digits) : 0.0;
      double tp = InpTakeProfit > 0 ? NormalizeDouble(currentTick.ask + InpTakeProfit * _Point, _Digits) : 0.0;
      trade.Buy(InpLotSize, _Symbol, currentTick.ask, sl, tp, "RSI MA EA");
   }

   // --- Sell condition ---
   // RSI last closed bar crossed above overbought AND current Bid is below MA
   if(rsiSellCross && currentTick.bid < bufferMA[0] && openPositions == 0)
   {
      double sl = InpStopLoss   > 0 ? NormalizeDouble(currentTick.bid + InpStopLoss   * _Point, _Digits) : 0.0;
      double tp = InpTakeProfit > 0 ? NormalizeDouble(currentTick.bid - InpTakeProfit * _Point, _Digits) : 0.0;
      trade.Sell(InpLotSize, _Symbol, currentTick.bid, sl, tp, "RSI MA EA");
   }
}

//+------------------------------------------------------------------+
//| Returns true only on the first tick of a new bar                  |
//+------------------------------------------------------------------+
bool IsNewBarOpen()
{
   static datetime previousTime = 0;
   datetime currentTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(previousTime != currentTime)
   {
      previousTime = currentTime;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Count open positions for this EA (by magic number)               |
//+------------------------------------------------------------------+
int CountOpenPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL) == _Symbol
            && PositionGetInteger(POSITION_MAGIC) == 112233)
            count++;
      }
   }
   return count;
}

//+------------------------------------------------------------------+
//| Close all positions of a given type for this EA                   |
//+------------------------------------------------------------------+
void ClosePositions(ENUM_POSITION_TYPE posType)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL) == _Symbol
            && PositionGetInteger(POSITION_MAGIC) == 112233
            && (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == posType)
         {
            trade.PositionClose(ticket);
         }
      }
   }
}
//+------------------------------------------------------------------+
