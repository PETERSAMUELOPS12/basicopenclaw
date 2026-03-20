//+------------------------------------------------------------------+
//|  Adaptive Moving Average Strategy v10 — DCA Long Only            |
//|                                                                    |
//|  Logic:                                                           |
//|  1. First entry: RSI oversold + MACD histogram turning up        |
//|  2. If price drops further → DCA: add another position every     |
//|     N x ATR drop, lowering the average entry price               |
//|  3. When TOTAL profit across ALL positions is positive → close   |
//|     ALL positions at once for profit                              |
//|  4. Max DCA layers to limit exposure                             |
//|  5. No stop loss — DCA is the risk management                    |
//+------------------------------------------------------------------+
#property copyright "2026"
#property version   "10.00"

#include <Trade\Trade.mqh>

//--- Inputs: Adaptive Moving Average (trend context)
input int    InpAMAPeriod     = 10;   // AMA efficiency ratio period
input int    InpAMAFastPeriod = 2;    // AMA fast smoothing period
input int    InpAMASlowPeriod = 30;   // AMA slow smoothing period

//--- Inputs: RSI
input int    InpRSIPeriod     = 14;   // RSI period
input double InpRSIOSLevel    = 35.0; // RSI oversold level (buy zone)

//--- Inputs: MACD histogram
input int    InpMACDFast      = 12;   // MACD fast EMA
input int    InpMACDSlow      = 26;   // MACD slow EMA
input int    InpMACDSignal    = 9;    // MACD signal
input int    InpHistoTurnBars = 2;    // Histogram must turn for N bars to confirm

//--- Inputs: Margin of Safety
input double InpMOSMinPct     = 0.3;  // Min drawdown % from swing high for long
input double InpMOSMaxPct     = 1.5;  // Max drawdown %
input int    InpSwingLookback = 20;   // Bars for swing

//--- Inputs: HTF trend filter
input ENUM_TIMEFRAMES InpHTFTimeframe = PERIOD_H4;
input int    InpHTFEMAPeriod  = 50;

//--- Inputs: ATR
input int    InpATRPeriod     = 14;

//--- Inputs: Session filter
input bool   InpUseSessionFilter = true;
input int    InpSessionStartHour = 7;
input int    InpSessionEndHour   = 20;

//--- Inputs: DCA settings
input double InpBaseLotSize   = 0.1;  // Base lot size for first entry
input double InpDCAMultiplier = 2.0;  // Martingale: each DCA layer = previous x this (2.0 = double)
input double InpDCADropATR    = 1.5;  // Add DCA layer every N x ATR price drop from last entry
input int    InpMaxDCALayers  = 5;    // Maximum number of DCA positions (including first)

//--- Inputs: Take profit
input double InpTPMarginPct   = 5.0;  // Close ALL when total profit >= N% of total margin used

//--- Inputs: Safety
input double InpMaxTotalLossPct = 100.0; // Emergency: close ALL if total loss > N% of total margin
input int    InpCooldownBars  = 3;

//+------------------------------------------------------------------+
int     handleAMA, handleHTFEMA, handleATR, handleRSI, handleMACD;
double  bufferAMA[], bufferHTFEMA[], bufferATR[], bufferRSI[];
MqlTick currentTick;
CTrade  trade;
int     cooldownCounter = 0;
double  lastEntryPrice  = 0;  // price of the most recent DCA entry

//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(334455);
   trade.SetDeviationInPoints(10);

   handleAMA = iAMA(_Symbol, PERIOD_CURRENT, InpAMAPeriod, InpAMAFastPeriod, InpAMASlowPeriod, 0, PRICE_CLOSE);
   if(handleAMA == INVALID_HANDLE) { Alert("Failed: AMA"); return INIT_FAILED; }

   handleHTFEMA = iMA(_Symbol, InpHTFTimeframe, InpHTFEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   if(handleHTFEMA == INVALID_HANDLE) { Alert("Failed: HTF EMA"); return INIT_FAILED; }

   handleATR = iATR(_Symbol, PERIOD_CURRENT, InpATRPeriod);
   if(handleATR == INVALID_HANDLE) { Alert("Failed: ATR"); return INIT_FAILED; }

   handleRSI = iRSI(_Symbol, PERIOD_CURRENT, InpRSIPeriod, PRICE_CLOSE);
   if(handleRSI == INVALID_HANDLE) { Alert("Failed: RSI"); return INIT_FAILED; }

   handleMACD = iMACD(_Symbol, PERIOD_CURRENT, InpMACDFast, InpMACDSlow, InpMACDSignal, PRICE_CLOSE);
   if(handleMACD == INVALID_HANDLE) { Alert("Failed: MACD"); return INIT_FAILED; }

   ArraySetAsSeries(bufferAMA, true);
   ArraySetAsSeries(bufferHTFEMA, true);
   ArraySetAsSeries(bufferATR, true);
   ArraySetAsSeries(bufferRSI, true);

   PrintFormat("AMA v10 DCA | Base=%.2f lots | DCA mult=%.1f | DCA drop=%.1fxATR | MaxLayers=%d | TP=%.0f%% margin",
               InpBaseLotSize, InpDCAMultiplier, InpDCADropATR, InpMaxDCALayers, InpTPMarginPct);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(handleAMA);
   IndicatorRelease(handleHTFEMA);
   IndicatorRelease(handleATR);
   IndicatorRelease(handleRSI);
   IndicatorRelease(handleMACD);
}

//+------------------------------------------------------------------+
void OnTick()
{
   if(!IsNewBarOpen()) return;
   if(!SymbolInfoTick(_Symbol, currentTick)) return;

   // Read indicators
   int histoBars = InpHistoTurnBars + 2;
   double macdMain[], macdSignal[];
   ArraySetAsSeries(macdMain, true);
   ArraySetAsSeries(macdSignal, true);

   if(CopyBuffer(handleAMA, 0, 1, 2, bufferAMA) != 2) return;
   if(CopyBuffer(handleHTFEMA, 0, 0, 1, bufferHTFEMA) != 1) return;
   if(CopyBuffer(handleATR, 0, 1, 1, bufferATR) != 1) return;
   if(CopyBuffer(handleRSI, 0, 1, 2, bufferRSI) != 2) return;
   if(CopyBuffer(handleMACD, 0, 1, histoBars, macdMain) != histoBars) return;
   if(CopyBuffer(handleMACD, 1, 1, histoBars, macdSignal) != histoBars) return;

   double histo[];
   ArrayResize(histo, histoBars);
   for(int j = 0; j < histoBars; j++)
      histo[j] = macdMain[j] - macdSignal[j];

   double amaVal    = bufferAMA[0];
   double htfEMA    = bufferHTFEMA[0];
   double atrVal    = bufferATR[0];
   double rsiLast   = bufferRSI[0];
   double rsiPrev   = bufferRSI[1];
   double closeLast = iClose(_Symbol, PERIOD_CURRENT, 1);

   if(cooldownCounter > 0) cooldownCounter--;

   // Count our open positions and get total P&L
   int    posCount    = 0;
   double totalProfit = 0;
   double totalMargin = 0;
   double totalLots   = 0;
   double weightedEntry = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != 334455) continue;

      double lots   = PositionGetDouble(POSITION_VOLUME);
      double openPr = PositionGetDouble(POSITION_PRICE_OPEN);
      double profit = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);

      posCount++;
      totalProfit += profit;
      totalLots   += lots;
      weightedEntry += openPr * lots;

      // Calculate margin for this position
      double posMargin = 0;
      if(!OrderCalcMargin(ORDER_TYPE_BUY, _Symbol, lots, openPr, posMargin))
         posMargin = lots * SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE) * openPr
                   / (double)AccountInfoInteger(ACCOUNT_LEVERAGE);
      totalMargin += posMargin;
   }

   double avgEntry = (totalLots > 0) ? weightedEntry / totalLots : 0;

   // -------------------------------------------------------------------
   // POSITION MANAGEMENT: check total P&L across ALL DCA positions
   // -------------------------------------------------------------------
   if(posCount > 0)
   {
      // TP: close ALL when total profit >= X% of total margin used
      double targetProfit = totalMargin * InpTPMarginPct / 100.0;
      if(totalProfit >= targetProfit && targetProfit > 0)
      {
         PrintFormat("DCA TP HIT | Positions=%d | TotalLots=%.2f | AvgEntry=%.5f | Profit=%.2f >= Target=%.2f",
                     posCount, totalLots, avgEntry, totalProfit, targetProfit);
         CloseAllPositions();
         lastEntryPrice = 0;
         cooldownCounter = InpCooldownBars;
         return;
      }

      // Emergency: close ALL if total loss exceeds max
      if(InpMaxTotalLossPct > 0 && totalMargin > 0)
      {
         double maxLoss = totalMargin * InpMaxTotalLossPct / 100.0;
         if(MathAbs(totalProfit) >= maxLoss && totalProfit < 0)
         {
            PrintFormat("DCA EMERGENCY | Positions=%d | Loss=%.2f >= MaxLoss=%.2f | Closing ALL",
                        posCount, totalProfit, -maxLoss);
            CloseAllPositions();
            lastEntryPrice = 0;
            cooldownCounter = InpCooldownBars * 3;
            return;
         }
      }

      // -------------------------------------------------------------------
      // DCA: add another layer if price dropped enough from last entry
      // -------------------------------------------------------------------
      if(posCount < InpMaxDCALayers && lastEntryPrice > 0 && atrVal > 0)
      {
         double dropFromLastEntry = lastEntryPrice - currentTick.ask;
         double dcaThreshold = InpDCADropATR * atrVal;

         if(dropFromLastEntry >= dcaThreshold)
         {
            // Calculate DCA lot size (can increase with each layer)
            double dcaLots = NormalizeDouble(InpBaseLotSize * MathPow(InpDCAMultiplier, posCount), 2);
            double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
            if(dcaLots < minLot) dcaLots = minLot;

            string comment = StringFormat("DCA#%d RSI=%.0f AvgE=%.5f", posCount + 1, rsiLast, avgEntry);
            if(trade.Buy(dcaLots, _Symbol, currentTick.ask, 0, 0, comment))
            {
               lastEntryPrice = currentTick.ask;
               PrintFormat("DCA #%d | Price=%.5f | Drop=%.5f (%.1fxATR) | Lots=%.2f | AvgEntry=%.5f | TotalLots=%.2f",
                           posCount + 1, currentTick.ask, dropFromLastEntry,
                           dropFromLastEntry / atrVal, dcaLots, avgEntry, totalLots + dcaLots);
            }
         }
      }

      return;  // Don't look for new first entries while DCA is active
   }

   // -------------------------------------------------------------------
   // FIRST ENTRY LOGIC (only when no positions open)
   // -------------------------------------------------------------------
   if(cooldownCounter > 0) return;

   bool sessionOK = true;
   if(InpUseSessionFilter)
   {
      MqlDateTime dt;
      TimeCurrent(dt);
      sessionOK = (dt.hour >= InpSessionStartHour && dt.hour < InpSessionEndHour);
   }
   if(!sessionOK) return;

   // No falling knife filter
   double recentHigh4 = iHigh(_Symbol, PERIOD_CURRENT, 1);
   double recentLow4  = iLow(_Symbol, PERIOD_CURRENT, 1);
   for(int n = 2; n <= 4; n++)
   {
      double h = iHigh(_Symbol, PERIOD_CURRENT, n);
      double l = iLow(_Symbol, PERIOD_CURRENT, n);
      if(h > recentHigh4) recentHigh4 = h;
      if(l < recentLow4)  recentLow4  = l;
   }
   double recentDrop = recentHigh4 - closeLast;
   bool fallingKnife = (recentDrop > 2.0 * atrVal);
   double lastBody = closeLast - iOpen(_Symbol, PERIOD_CURRENT, 1);
   bool bigBearCandle = (lastBody < -1.5 * atrVal);

   // MACD histogram turning up
   bool histoTurningUp = true;
   bool histoWasNeg    = (histo[InpHistoTurnBars] < 0);
   for(int k = 0; k < InpHistoTurnBars; k++)
   {
      if(histo[k] <= histo[k + 1]) { histoTurningUp = false; break; }
   }
   histoTurningUp = histoTurningUp && histoWasNeg;

   // RSI
   bool rsiOversold      = (rsiLast <= InpRSIOSLevel);
   bool rsiTurningFromOS = (rsiPrev <= InpRSIOSLevel && rsiLast > InpRSIOSLevel);
   bool buyRSI = rsiOversold || rsiTurningFromOS;

   // HTF + MOS
   bool htfBullish = (closeLast > htfEMA);

   double swingHigh = 0;
   for(int i = 1; i <= InpSwingLookback; i++)
   {
      double hi = iHigh(_Symbol, PERIOD_CURRENT, i);
      if(hi > swingHigh) swingHigh = hi;
   }
   double dropFromHigh = (swingHigh > 0) ? (swingHigh - closeLast) / swingHigh * 100.0 : 0;
   bool longMOS = (dropFromHigh >= InpMOSMinPct && dropFromHigh <= InpMOSMaxPct);

   // -------------------------------------------------------------------
   // FIRST BUY: RSI oversold + MACD turning + HTF bullish + MOS
   // -------------------------------------------------------------------
   if(buyRSI && histoTurningUp && htfBullish && longMOS
      && !fallingKnife && !bigBearCandle)
   {
      double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      double lots = InpBaseLotSize;
      if(lots < minLot) lots = minLot;

      string comment = StringFormat("BUY#1 RSI=%.0f MoS=%.1f%%", rsiLast, dropFromHigh);
      if(trade.Buy(lots, _Symbol, currentTick.ask, 0, 0, comment))
      {
         lastEntryPrice = currentTick.ask;
         PrintFormat("FIRST BUY | RSI=%.1f | MoS=%.1f%% | Lots=%.2f | Price=%.5f",
                     rsiLast, dropFromHigh, lots, currentTick.ask);
      }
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
