//+------------------------------------------------------------------+
//|  Adaptive Moving Average Strategy  (Long only)                    |
//|                                                                    |
//|  Entry: bar closes ABOVE the AMA → buy on next bar open          |
//|  Exit:  price closes back BELOW the AMA → close position         |
//+------------------------------------------------------------------+
#property copyright "2026"
#property version   "1.00"

#include <Trade\Trade.mqh>

//--- Inputs: Adaptive Moving Average (Perry Kaufman's KAMA)
input int    InpAMAPeriod    = 10;   // AMA efficiency ratio period
input int    InpAMAFastPeriod = 2;   // AMA fast smoothing period
input int    InpAMASlowPeriod = 30;  // AMA slow smoothing period

//--- Inputs: Trade management
input double InpLotSize      = 0.1;  // Lot size
input int    InpStopLoss     = 200;  // Stop loss in points (safety net, 0=disabled)

//+------------------------------------------------------------------+
int     handleAMA;
double  bufferAMA[];
MqlTick currentTick;
CTrade  trade;

//+------------------------------------------------------------------+
int OnInit()
{
   if(InpAMAPeriod <= 1) { Alert("AMA period must be > 1"); return INIT_PARAMETERS_INCORRECT; }

   trade.SetExpertMagicNumber(334455);

   handleAMA = iAMA(_Symbol, PERIOD_CURRENT, InpAMAPeriod, InpAMAFastPeriod, InpAMASlowPeriod, 0, PRICE_CLOSE);
   if(handleAMA == INVALID_HANDLE)
   {
      Alert("Failed to create AMA handle");
      return INIT_FAILED;
   }

   ArraySetAsSeries(bufferAMA, true);

   PrintFormat("AMA Strategy | AMA(%d,%d,%d) | Lot=%.2f | SL=%d pts",
               InpAMAPeriod, InpAMAFastPeriod, InpAMASlowPeriod, InpLotSize, InpStopLoss);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(handleAMA);
}

//+------------------------------------------------------------------+
void OnTick()
{
   if(!IsNewBarOpen()) return;
   if(!SymbolInfoTick(_Symbol, currentTick)) return;

   // Read last 2 confirmed closed bars (shift=1)
   if(CopyBuffer(handleAMA, 0, 1, 2, bufferAMA) != 2) return;

   double amaLast = bufferAMA[0];   // last closed bar AMA value
   double amaPrev = bufferAMA[1];   // bar before that

   // Last closed bar close prices
   double closeLast = iClose(_Symbol, PERIOD_CURRENT, 1);
   double closePrev = iClose(_Symbol, PERIOD_CURRENT, 2);

   // Crossover detection on last two closed bars
   bool crossAbove = (closePrev <= amaPrev && closeLast > amaLast);  // price crossed above AMA
   bool crossBelow = (closePrev >= amaPrev && closeLast < amaLast);  // price crossed below AMA

   int posType = GetOpenPositionType();  // -1=none, 0=buy

   // -------------------------------------------------------------------
   // LONG EXIT: close when price crosses back below AMA
   // -------------------------------------------------------------------
   if(posType == POSITION_TYPE_BUY && crossBelow)
   {
      CloseAllPositions();
      posType = -1;
   }

   // -------------------------------------------------------------------
   // LONG ENTRY: price broke above AMA
   // -------------------------------------------------------------------
   if(posType == -1 && crossAbove)
   {
      double sl = InpStopLoss > 0 ? NormalizeDouble(currentTick.ask - InpStopLoss * _Point, _Digits) : 0.0;
      trade.Buy(InpLotSize, _Symbol, currentTick.ask, sl, 0.0, "AMA-Long");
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
//| Returns position type (0=buy, 1=sell) or -1 if no position       |
//+------------------------------------------------------------------+
int GetOpenPositionType()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket)
         && PositionGetString(POSITION_SYMBOL) == _Symbol
         && PositionGetInteger(POSITION_MAGIC) == 334455)
         return (int)PositionGetInteger(POSITION_TYPE);
   }
   return -1;
}

//+------------------------------------------------------------------+
void CloseAllPositions()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket)
         && PositionGetString(POSITION_SYMBOL) == _Symbol
         && PositionGetInteger(POSITION_MAGIC) == 334455)
         trade.PositionClose(ticket);
   }
}
//+------------------------------------------------------------------+
