//+------------------------------------------------------------------+
//|  Price Action Engulfing Strategy v2 — DCA Long Only              |
//|                                                                    |
//|  Improvements over v1:                                            |
//|  1. Account-based risk: lot size = % of equity, not fixed lots   |
//|  2. Flat DCA (same lot each layer) instead of martingale         |
//|  3. Max total exposure cap as % of equity                        |
//|  4. Wider DCA spacing that increases with each layer             |
//|  5. Tighter emergency stop (30% of margin, not 100%)            |
//|  6. DCA only on fresh bullish engulfing (not blind averaging)    |
//|  7. Max bars in trade — cut losers that don't recover            |
//+------------------------------------------------------------------+
#property copyright "2026"
#property version   "2.00"

#include <Trade\Trade.mqh>

//--- Inputs: ATR
input int    InpATRPeriod     = 14;    // ATR period

//--- Inputs: Engulfing pattern
input double InpMinEngulfRatio  = 1.2;   // Min ratio: bull body / bear body
input double InpMinBodyATR      = 0.3;   // Min bullish body size as fraction of ATR
input bool   InpRequireLowerWick = true; // Require lower wick >= 30% of body

//--- Inputs: HTF trend filter
input ENUM_TIMEFRAMES InpHTFTimeframe = PERIOD_H4;
input int    InpHTFEMAPeriod  = 50;

//--- Inputs: Session filter
input bool   InpUseSessionFilter = true;
input int    InpSessionStartHour = 7;
input int    InpSessionEndHour   = 20;

//--- Inputs: Risk management
input double InpRiskPctPerEntry  = 1.0;  // Risk % of equity per entry (for lot sizing)
input double InpMaxTotalRiskPct  = 5.0;  // Max total exposure: stop opening if margin > N% of equity
input int    InpMaxDCALayers     = 3;    // Max DCA layers (including first) — reduced from 5

//--- Inputs: DCA spacing
input double InpDCADropATR       = 2.0;  // First DCA after N x ATR drop from last entry
input double InpDCASpacingGrowth = 1.5;  // Each subsequent DCA requires N x previous spacing

//--- Inputs: DCA re-entry filter
input bool   InpDCARequireEngulfing = true; // DCA only on a new bullish engulfing (not blind)

//--- Inputs: Take profit
input double InpTPMarginPct   = 3.0;   // Close ALL when total profit >= N% of total margin used

//--- Inputs: Safety
input double InpMaxTotalLossPct = 30.0; // Emergency: close ALL if total loss > N% of total margin
input int    InpMaxBarsInTrade  = 200;  // Max bars in trade before cutting (0 = disabled)
input int    InpCooldownBars    = 5;    // Bars to wait after closing before new entry

//+------------------------------------------------------------------+
int     handleHTFEMA, handleATR;
double  bufferHTFEMA[], bufferATR[];
MqlTick currentTick;
CTrade  trade;
int     cooldownCounter  = 0;
double  lastEntryPrice   = 0;
int     barsInTrade      = 0;
double  firstEntryPrice  = 0;  // track the very first entry for spacing calc

//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(334467);
   trade.SetDeviationInPoints(10);

   handleHTFEMA = iMA(_Symbol, InpHTFTimeframe, InpHTFEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   if(handleHTFEMA == INVALID_HANDLE) { Alert("Failed: HTF EMA"); return INIT_FAILED; }

   handleATR = iATR(_Symbol, PERIOD_CURRENT, InpATRPeriod);
   if(handleATR == INVALID_HANDLE) { Alert("Failed: ATR"); return INIT_FAILED; }

   ArraySetAsSeries(bufferHTFEMA, true);
   ArraySetAsSeries(bufferATR, true);

   PrintFormat("Engulfing DCA v2 | Risk=%.1f%% per entry | MaxExposure=%.1f%% | MaxLayers=%d | TP=%.0f%% | EmergStop=%.0f%%",
               InpRiskPctPerEntry, InpMaxTotalRiskPct, InpMaxDCALayers, InpTPMarginPct, InpMaxTotalLossPct);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(handleHTFEMA);
   IndicatorRelease(handleATR);
}

//+------------------------------------------------------------------+
//| Calculate lot size based on % of equity                          |
//+------------------------------------------------------------------+
double CalcLotSize(double riskPct)
{
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double riskAmount = equity * riskPct / 100.0;

   // Calculate lot size: risk amount / (contract size * price / leverage)
   double price = currentTick.ask;
   double contractSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE);
   long leverage = AccountInfoInteger(ACCOUNT_LEVERAGE);
   if(leverage <= 0) leverage = 100;

   double marginPerLot = contractSize * price / (double)leverage;
   double lots = (marginPerLot > 0) ? riskAmount / marginPerLot : 0;

   // Normalize to symbol constraints
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   if(lots < minLot) lots = minLot;
   if(lots > maxLot) lots = maxLot;
   lots = MathFloor(lots / lotStep) * lotStep;
   lots = NormalizeDouble(lots, 2);

   return lots;
}

//+------------------------------------------------------------------+
//| Detect bullish engulfing on bar[1] engulfing bar[2]              |
//+------------------------------------------------------------------+
bool IsBullishEngulfing(double atrVal)
{
   double open1  = iOpen(_Symbol, PERIOD_CURRENT, 1);
   double close1 = iClose(_Symbol, PERIOD_CURRENT, 1);
   double low1   = iLow(_Symbol, PERIOD_CURRENT, 1);

   double open2  = iOpen(_Symbol, PERIOD_CURRENT, 2);
   double close2 = iClose(_Symbol, PERIOD_CURRENT, 2);

   // Bar[2] bearish, Bar[1] bullish
   if(close2 >= open2) return false;
   if(close1 <= open1) return false;

   double bearBody = open2 - close2;
   double bullBody = close1 - open1;

   // Body must engulf
   if(open1 > close2 || close1 < open2) return false;

   // Minimum engulfing ratio
   if(bearBody > 0 && (bullBody / bearBody) < InpMinEngulfRatio) return false;

   // Minimum body size relative to ATR
   if(atrVal > 0 && bullBody < InpMinBodyATR * atrVal) return false;

   // Lower wick filter
   if(InpRequireLowerWick)
   {
      double lowerWick = MathMin(open1, close1) - low1;
      if(lowerWick < 0.3 * bullBody) return false;
   }

   return true;
}

//+------------------------------------------------------------------+
void OnTick()
{
   if(!IsNewBarOpen()) return;
   if(!SymbolInfoTick(_Symbol, currentTick)) return;

   // Read indicators
   if(CopyBuffer(handleHTFEMA, 0, 0, 1, bufferHTFEMA) != 1) return;
   if(CopyBuffer(handleATR, 0, 1, 1, bufferATR) != 1) return;

   double htfEMA    = bufferHTFEMA[0];
   double atrVal    = bufferATR[0];
   double closeLast = iClose(_Symbol, PERIOD_CURRENT, 1);

   if(cooldownCounter > 0) cooldownCounter--;

   // -------------------------------------------------------------------
   // Count open positions and get total P&L
   // -------------------------------------------------------------------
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
      if(PositionGetInteger(POSITION_MAGIC) != 334467) continue;

      double lots   = PositionGetDouble(POSITION_VOLUME);
      double openPr = PositionGetDouble(POSITION_PRICE_OPEN);
      double profit = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);

      posCount++;
      totalProfit += profit;
      totalLots   += lots;
      weightedEntry += openPr * lots;

      double posMargin = 0;
      if(!OrderCalcMargin(ORDER_TYPE_BUY, _Symbol, lots, openPr, posMargin))
         posMargin = lots * SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE) * openPr
                   / (double)AccountInfoInteger(ACCOUNT_LEVERAGE);
      totalMargin += posMargin;
   }

   double avgEntry = (totalLots > 0) ? weightedEntry / totalLots : 0;
   double equity   = AccountInfoDouble(ACCOUNT_EQUITY);

   // -------------------------------------------------------------------
   // POSITION MANAGEMENT
   // -------------------------------------------------------------------
   if(posCount > 0)
   {
      barsInTrade++;

      // TP: close ALL when total profit >= X% of total margin used
      double targetProfit = totalMargin * InpTPMarginPct / 100.0;
      if(totalProfit >= targetProfit && targetProfit > 0)
      {
         PrintFormat("DCA TP HIT | Pos=%d | Lots=%.2f | AvgEntry=%.5f | Profit=%.2f >= Target=%.2f | Bars=%d",
                     posCount, totalLots, avgEntry, totalProfit, targetProfit, barsInTrade);
         CloseAllPositions();
         ResetTradeState();
         cooldownCounter = InpCooldownBars;
         return;
      }

      // Emergency stop: close ALL if total loss exceeds % of margin
      if(InpMaxTotalLossPct > 0 && totalMargin > 0)
      {
         double maxLoss = totalMargin * InpMaxTotalLossPct / 100.0;
         if(totalProfit < 0 && MathAbs(totalProfit) >= maxLoss)
         {
            PrintFormat("EMERGENCY STOP | Pos=%d | Loss=%.2f >= MaxLoss=%.2f (%.0f%% of margin) | Bars=%d",
                        posCount, totalProfit, -maxLoss, InpMaxTotalLossPct, barsInTrade);
            CloseAllPositions();
            ResetTradeState();
            cooldownCounter = InpCooldownBars * 3;
            return;
         }
      }

      // Time stop: cut if trade has been open too long without recovery
      if(InpMaxBarsInTrade > 0 && barsInTrade >= InpMaxBarsInTrade && totalProfit < 0)
      {
         PrintFormat("TIME STOP | Pos=%d | Bars=%d >= Max=%d | Profit=%.2f | Cutting losses",
                     posCount, barsInTrade, InpMaxBarsInTrade, totalProfit);
         CloseAllPositions();
         ResetTradeState();
         cooldownCounter = InpCooldownBars * 2;
         return;
      }

      // -------------------------------------------------------------------
      // DCA: add layer if price dropped enough AND conditions are met
      // -------------------------------------------------------------------
      if(posCount < InpMaxDCALayers && lastEntryPrice > 0 && atrVal > 0)
      {
         // Check max exposure cap: don't DCA if we're already too exposed
         double exposurePct = (equity > 0) ? (totalMargin / equity) * 100.0 : 100.0;
         if(exposurePct >= InpMaxTotalRiskPct)
         {
            // Too exposed — skip DCA
         }
         else
         {
            // DCA spacing grows with each layer: layer2 = base, layer3 = base*growth, etc.
            double spacingMultiplier = InpDCADropATR * MathPow(InpDCASpacingGrowth, posCount - 1);
            double dropFromLastEntry = lastEntryPrice - currentTick.ask;
            double dcaThreshold = spacingMultiplier * atrVal;

            if(dropFromLastEntry >= dcaThreshold)
            {
               // Optionally require a new engulfing pattern for DCA (not blind averaging)
               bool dcaSignalOK = true;
               if(InpDCARequireEngulfing)
                  dcaSignalOK = IsBullishEngulfing(atrVal);

               if(dcaSignalOK)
               {
                  // Flat lot size (same as first entry) — no martingale
                  double dcaLots = CalcLotSize(InpRiskPctPerEntry);

                  string comment = StringFormat("DCA#%d AvgE=%.5f", posCount + 1, avgEntry);
                  if(trade.Buy(dcaLots, _Symbol, currentTick.ask, 0, 0, comment))
                  {
                     lastEntryPrice = currentTick.ask;
                     PrintFormat("DCA #%d | Price=%.5f | Drop=%.5f (%.1fxATR) | Lots=%.2f | AvgEntry=%.5f | TotalLots=%.2f | Exposure=%.1f%%",
                                 posCount + 1, currentTick.ask, dropFromLastEntry,
                                 dropFromLastEntry / atrVal, dcaLots, avgEntry, totalLots + dcaLots, exposurePct);
                  }
               }
            }
         }
      }

      return;  // Don't look for new first entries while DCA is active
   }

   // -------------------------------------------------------------------
   // FIRST ENTRY — Bullish Engulfing (only when no positions open)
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

   // Bullish engulfing detection
   if(!IsBullishEngulfing(atrVal)) return;

   // No falling knife filter
   double recentHigh = iHigh(_Symbol, PERIOD_CURRENT, 1);
   for(int n = 2; n <= 4; n++)
   {
      double h = iHigh(_Symbol, PERIOD_CURRENT, n);
      if(h > recentHigh) recentHigh = h;
   }
   double recentDrop = recentHigh - closeLast;
   if(recentDrop > 2.0 * atrVal) return;

   // HTF trend filter
   if(closeLast <= htfEMA) return;

   // -------------------------------------------------------------------
   // FIRST BUY
   // -------------------------------------------------------------------
   double lots = CalcLotSize(InpRiskPctPerEntry);

   double bullBody = iClose(_Symbol, PERIOD_CURRENT, 1) - iOpen(_Symbol, PERIOD_CURRENT, 1);

   string comment = StringFormat("BUY#1 Engulf BullBody=%.1fATR", bullBody / atrVal);
   if(trade.Buy(lots, _Symbol, currentTick.ask, 0, 0, comment))
   {
      lastEntryPrice  = currentTick.ask;
      firstEntryPrice = currentTick.ask;
      barsInTrade     = 0;
      PrintFormat("FIRST BUY | Engulfing | BullBody=%.1fxATR | Lots=%.2f | Price=%.5f | Equity=%.2f",
                  bullBody / atrVal, lots, currentTick.ask, equity);
   }
}

//+------------------------------------------------------------------+
void ResetTradeState()
{
   lastEntryPrice  = 0;
   firstEntryPrice = 0;
   barsInTrade     = 0;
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
         && PositionGetInteger(POSITION_MAGIC) == 334467)
         trade.PositionClose(ticket);
   }
}
//+------------------------------------------------------------------+
