//+------------------------------------------------------------------+
//| Swing EA V8 - DCA Strategy                                       |
//| Logic:                                                           |
//|   1. First swing signal -> open position (BUY or SELL)           |
//|   2. Price goes against you -> DCA (add at better price)         |
//|   3. All positions profitable as a group -> close all             |
//|   4. Max DCA layers to limit risk                                |
//|   5. Hard stop: close all if drawdown >= X%                      |
//+------------------------------------------------------------------+
#property copyright "naelchris 2026"
#property version   "8.00"
#property strict

#include <Trade\Trade.mqh>

//--- Input parameters
input group "Swing Detection"
input int    InpSwingStrength    = 5;       // Swing strength (bars left/right)
input int    InpLookback         = 100;     // Bars to scan for visuals

input group "DCA Settings"
input double InpBaseLot          = 0.05;    // Base lot size (first entry)
input double InpDCAMultiplier    = 1.5;     // Lot multiplier per DCA layer
input int    InpMaxDCALayers     = 4;       // Max DCA entries (including first)
input double InpDCADistATRMult   = 1.5;     // Min distance between DCA entries (x ATR)

input group "Exit Rules"
input double InpTakeProfitPct    = 1.0;     // Close all when total profit >= X% of balance
input double InpMaxDrawdownPct   = 15.0;    // Hard stop: close all if DD >= X%
input int    InpMagicNumber      = 345678;  // Magic Number

input group "Trend Filter"
input int    InpFastEMA          = 9;       // Fast EMA
input int    InpSlowEMA          = 21;      // Slow EMA
input int    InpATRPeriod        = 14;      // ATR Period

input group "Visuals"
input bool   InpShowDashboard    = true;    // Show Dashboard
input bool   InpDrawTrendlines   = true;    // Draw trendlines
input bool   InpDrawSwingArrows  = true;    // Draw swing arrows

//--- Global variables
CTrade trade;
int handleFastEMA, handleSlowEMA, handleATR;

double peakEquity = 0;

//--- DCA state
int    dcaDirection   = 0;     // 1=long, -1=short, 0=no position
int    dcaLayerCount  = 0;     // how many entries so far
double dcaLastEntryPrice = 0;  // price of last DCA entry
datetime lastProcessedSwingTime = 0;
int trendDirection = 0;

struct SwingPoint
{
   double   price;
   int      barIndex;
   datetime time;
};

SwingPoint swingHighs[];
SwingPoint swingLows[];

//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(10);
   trade.SetTypeFilling(ORDER_FILLING_IOC);

   handleFastEMA = iMA(_Symbol, PERIOD_CURRENT, InpFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   handleSlowEMA = iMA(_Symbol, PERIOD_CURRENT, InpSlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   handleATR     = iATR(_Symbol, PERIOD_CURRENT, InpATRPeriod);

   if(handleFastEMA == INVALID_HANDLE || handleSlowEMA == INVALID_HANDLE || handleATR == INVALID_HANDLE)
   {
      Print("Error creating indicator handles");
      return INIT_FAILED;
   }

   peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   Print(StringFormat("Swing DCA V8 | Balance: %.2f | Layers: %d | TP: %.1f%%",
         AccountInfoDouble(ACCOUNT_BALANCE), InpMaxDCALayers, InpTakeProfitPct));
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(handleFastEMA);
   IndicatorRelease(handleSlowEMA);
   IndicatorRelease(handleATR);
   ObjectsDeleteAll(0, "TLEA_");
}

//+------------------------------------------------------------------+
bool IsSwingHigh(int bar, int strength)
{
   double h = iHigh(_Symbol, PERIOD_CURRENT, bar);
   for(int i = 1; i <= strength; i++)
   {
      if(iHigh(_Symbol, PERIOD_CURRENT, bar + i) >= h) return false;
      if(bar - i < 0) return false;
      if(iHigh(_Symbol, PERIOD_CURRENT, bar - i) >= h) return false;
   }
   return true;
}

bool IsSwingLow(int bar, int strength)
{
   double l = iLow(_Symbol, PERIOD_CURRENT, bar);
   for(int i = 1; i <= strength; i++)
   {
      if(iLow(_Symbol, PERIOD_CURRENT, bar + i) <= l) return false;
      if(bar - i < 0) return false;
      if(iLow(_Symbol, PERIOD_CURRENT, bar - i) <= l) return false;
   }
   return true;
}

//+------------------------------------------------------------------+
void ScanSwingPoints()
{
   ArrayResize(swingHighs, 0);
   ArrayResize(swingLows, 0);
   for(int bar = InpSwingStrength; bar < InpLookback - InpSwingStrength; bar++)
   {
      if(IsSwingHigh(bar, InpSwingStrength))
      {
         int sz = ArraySize(swingHighs);
         ArrayResize(swingHighs, sz + 1);
         swingHighs[sz].price    = iHigh(_Symbol, PERIOD_CURRENT, bar);
         swingHighs[sz].barIndex = bar;
         swingHighs[sz].time     = iTime(_Symbol, PERIOD_CURRENT, bar);
      }
      if(IsSwingLow(bar, InpSwingStrength))
      {
         int sz = ArraySize(swingLows);
         ArrayResize(swingLows, sz + 1);
         swingLows[sz].price    = iLow(_Symbol, PERIOD_CURRENT, bar);
         swingLows[sz].barIndex = bar;
         swingLows[sz].time     = iTime(_Symbol, PERIOD_CURRENT, bar);
      }
   }
}

//+------------------------------------------------------------------+
bool GetIndicators(double &fastEMA[], double &slowEMA[], double &atr[])
{
   ArraySetAsSeries(fastEMA, true);
   ArraySetAsSeries(slowEMA, true);
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(handleFastEMA, 0, 0, 5, fastEMA) < 5) return false;
   if(CopyBuffer(handleSlowEMA, 0, 0, 5, slowEMA) < 5) return false;
   if(CopyBuffer(handleATR, 0, 0, 3, atr) < 3) return false;
   return true;
}

//+------------------------------------------------------------------+
int DetermineTrend(double &fastEMA[], double &slowEMA[])
{
   bool fastAboveSlow = (fastEMA[1] > slowEMA[1]);
   bool fastBelowSlow = (fastEMA[1] < slowEMA[1]);
   bool emaRising  = (fastEMA[1] > fastEMA[3]);
   bool emaFalling = (fastEMA[1] < fastEMA[3]);
   if(fastAboveSlow && emaRising) return 1;
   if(fastBelowSlow && emaFalling) return -1;
   return 0;
}

//+------------------------------------------------------------------+
//| Count positions for this EA                                      |
//+------------------------------------------------------------------+
int CountPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetSymbol(i) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
         count++;
   return count;
}

//+------------------------------------------------------------------+
//| Get total floating P/L across all DCA layers                     |
//+------------------------------------------------------------------+
double GetTotalPL()
{
   double pl = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetSymbol(i) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
         pl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   return pl;
}

//+------------------------------------------------------------------+
//| Get average entry price and total lots                           |
//+------------------------------------------------------------------+
void GetDCAInfo(double &avgPrice, double &totalLots, int &posCount)
{
   avgPrice = 0;
   totalLots = 0;
   posCount = 0;
   double weightedSum = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;

      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double lots = PositionGetDouble(POSITION_VOLUME);
      weightedSum += openPrice * lots;
      totalLots += lots;
      posCount++;
   }

   if(totalLots > 0)
      avgPrice = weightedSum / totalLots;
}

//+------------------------------------------------------------------+
//| Close ALL DCA positions                                          |
//+------------------------------------------------------------------+
void CloseAll(string reason)
{
   double pl = GetTotalPL();
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
      {
         ulong ticket = PositionGetInteger(POSITION_TICKET);
         trade.PositionClose(ticket);
      }
   }
   Print(StringFormat("CLOSED ALL [%s] Layers: %d | Total P/L: %.2f", reason, dcaLayerCount, pl));
   dcaDirection = 0;
   dcaLayerCount = 0;
   dcaLastEntryPrice = 0;
}

//+------------------------------------------------------------------+
//| Calculate DCA lot size for current layer                         |
//+------------------------------------------------------------------+
double CalcDCALot()
{
   double lots = InpBaseLot;
   for(int i = 1; i < dcaLayerCount; i++)
      lots *= InpDCAMultiplier;

   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   lots = MathMax(lots, minLot);
   lots = MathMin(lots, maxLot);
   lots = MathRound(lots / lotStep) * lotStep;
   return NormalizeDouble(lots, 2);
}

//+------------------------------------------------------------------+
//| Visuals                                                          |
//+------------------------------------------------------------------+
void DrawTrendlines()
{
   if(!InpDrawTrendlines) return;
   ObjectsDeleteAll(0, "TLEA_TL_");
   if(ArraySize(swingLows) >= 2)
   {
      string name = "TLEA_TL_SUP";
      if(ObjectFind(0, name) >= 0) ObjectDelete(0, name);
      ObjectCreate(0, name, OBJ_TREND, 0, swingLows[1].time, swingLows[1].price, swingLows[0].time, swingLows[0].price);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrDodgerBlue);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 2);
      ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, true);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
   }
   if(ArraySize(swingHighs) >= 2)
   {
      string name = "TLEA_TL_RES";
      if(ObjectFind(0, name) >= 0) ObjectDelete(0, name);
      ObjectCreate(0, name, OBJ_TREND, 0, swingHighs[1].time, swingHighs[1].price, swingHighs[0].time, swingHighs[0].price);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrOrangeRed);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 2);
      ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, true);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
   }
}

void DrawSwingArrows()
{
   if(!InpDrawSwingArrows) return;
   ObjectsDeleteAll(0, "TLEA_SW_");
   for(int i = 0; i < ArraySize(swingHighs) && i < 15; i++)
   {
      string name = StringFormat("TLEA_SW_H%d", i);
      if(ObjectFind(0, name) >= 0) ObjectDelete(0, name);
      ObjectCreate(0, name, OBJ_ARROW, 0, swingHighs[i].time, swingHighs[i].price);
      ObjectSetInteger(0, name, OBJPROP_ARROWCODE, 218);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrOrangeRed);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 2);
   }
   for(int i = 0; i < ArraySize(swingLows) && i < 15; i++)
   {
      string name = StringFormat("TLEA_SW_L%d", i);
      if(ObjectFind(0, name) >= 0) ObjectDelete(0, name);
      ObjectCreate(0, name, OBJ_ARROW, 0, swingLows[i].time, swingLows[i].price);
      ObjectSetInteger(0, name, OBJPROP_ARROWCODE, 217);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrDodgerBlue);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 2);
   }
}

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

void UpdateDashboard(double bid, double atrVal, double totalPL, double ddPct,
                     double avgPrice, double totalLots, double fastEma, double slowEma)
{
   if(!InpShowDashboard) return;

   string bgName = "TLEA_DASH_BG";
   if(ObjectFind(0, bgName) < 0)
   {
      ObjectCreate(0, bgName, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, bgName, OBJPROP_XDISTANCE, 10);
      ObjectSetInteger(0, bgName, OBJPROP_YDISTANCE, 30);
      ObjectSetInteger(0, bgName, OBJPROP_XSIZE, 320);
      ObjectSetInteger(0, bgName, OBJPROP_YSIZE, 320);
      ObjectSetInteger(0, bgName, OBJPROP_BGCOLOR, clrWhiteSmoke);
      ObjectSetInteger(0, bgName, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, bgName, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, bgName, OBJPROP_COLOR, clrGray);
   }

   int row = 0, x = 15, y = 35, lineH = 20;
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double plPct = balance > 0 ? (totalPL / balance) * 100.0 : 0;

   DashLabel("TLEA_D01", x, y + lineH * row++,
             "=== SWING DCA V8 ===", clrNavy);

   DashLabel("TLEA_D02", x, y + lineH * row++,
             StringFormat("Price: %.5f  ATR: %.5f", bid, atrVal), clrBlack);

   string trendText = trendDirection == 1 ? "UP" : trendDirection == -1 ? "DOWN" : "FLAT";
   DashLabel("TLEA_D03", x, y + lineH * row++,
             StringFormat("Trend: %s  EMA%d/EMA%d", trendText, InpFastEMA, InpSlowEMA),
             trendDirection == 1 ? clrGreen : trendDirection == -1 ? clrRed : clrGray);

   string dirText = dcaDirection == 1 ? "LONG DCA" : dcaDirection == -1 ? "SHORT DCA" : "FLAT";
   DashLabel("TLEA_D04", x, y + lineH * row++,
             StringFormat("Direction: %s  Layers: %d/%d", dirText, dcaLayerCount, InpMaxDCALayers),
             dcaDirection == 1 ? clrGreen : dcaDirection == -1 ? clrRed : clrGray);

   DashLabel("TLEA_D05", x, y + lineH * row++,
             StringFormat("Avg Price: %.5f  Lots: %.2f", avgPrice, totalLots),
             clrBlack);

   DashLabel("TLEA_D06", x, y + lineH * row++,
             StringFormat("Total P/L: $%.2f (%.2f%%)", totalPL, plPct),
             totalPL >= 0 ? clrGreen : clrRed);

   double tpTarget = balance * (InpTakeProfitPct / 100.0);
   DashLabel("TLEA_D07", x, y + lineH * row++,
             StringFormat("TP target: $%.2f (%.1f%% of bal)", tpTarget, InpTakeProfitPct),
             clrDarkGreen);

   DashLabel("TLEA_D08", x, y + lineH * row++,
             StringFormat("Balance: %.2f  Equity: %.2f",
                balance, AccountInfoDouble(ACCOUNT_EQUITY)), clrBlack);

   DashLabel("TLEA_D09", x, y + lineH * row++,
             StringFormat("DD: %.1f%%/%.0f%%", ddPct, InpMaxDrawdownPct),
             ddPct >= InpMaxDrawdownPct * 0.7 ? clrRed : clrBlack);

   DashLabel("TLEA_D10", x, y + lineH * row++,
             StringFormat("Swings: %d V | %d U",
                ArraySize(swingHighs), ArraySize(swingLows)), clrBlack);

   DashLabel("TLEA_D11", x, y + lineH * row++,
             StringFormat("Base: %.2f  Mult: %.1fx  Dist: %.1fxATR",
                InpBaseLot, InpDCAMultiplier, InpDCADistATRMult), clrGray);

   //--- DCA layer breakdown
   string layerInfo = "Layers: ";
   double lot = InpBaseLot;
   for(int i = 0; i < InpMaxDCALayers; i++)
   {
      layerInfo += StringFormat("%.2f", lot);
      if(i < InpMaxDCALayers - 1) layerInfo += "+";
      lot *= InpDCAMultiplier;
   }
   DashLabel("TLEA_D12", x, y + lineH * row++, layerInfo, clrGray);

   ChartRedraw();
}

//+------------------------------------------------------------------+
void OnTick()
{
   double fastEMA[], slowEMA[], atr[];
   if(!GetIndicators(fastEMA, slowEMA, atr)) return;

   double atrVal = atr[1];
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double totalPL = GetTotalPL();

   if(equity > peakEquity) peakEquity = equity;
   double ddPct = (peakEquity > 0) ? ((peakEquity - equity) / peakEquity) * 100.0 : 0;

   //--- DCA info
   double avgPrice = 0, totalLots = 0;
   int posCount = 0;
   GetDCAInfo(avgPrice, totalLots, posCount);

   //--- Hard drawdown stop
   if(ddPct >= InpMaxDrawdownPct && posCount > 0)
   {
      CloseAll(StringFormat("DRAWDOWN %.1f%%", ddPct));
      peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      return;
   }

   //--- TAKE PROFIT: close all when total P/L >= X% of balance
   if(posCount > 0 && balance > 0)
   {
      double tpTarget = balance * (InpTakeProfitPct / 100.0);
      if(totalPL >= tpTarget)
      {
         CloseAll(StringFormat("TAKE PROFIT $%.2f >= $%.2f (%.1f%%)", totalPL, tpTarget, InpTakeProfitPct));
         peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
         return;
      }
   }

   //--- Sync state with actual positions
   if(posCount == 0 && dcaDirection != 0)
   {
      dcaDirection = 0;
      dcaLayerCount = 0;
      dcaLastEntryPrice = 0;
   }

   //--- New bar only for signals
   static datetime lastBarTime = 0;
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(currentBarTime == lastBarTime)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      UpdateDashboard(bid, atrVal, totalPL, ddPct, avgPrice, totalLots, fastEMA[1], slowEMA[1]);
      return;
   }
   lastBarTime = currentBarTime;

   trendDirection = DetermineTrend(fastEMA, slowEMA);
   ScanSwingPoints();
   DrawTrendlines();
   DrawSwingArrows();

   int checkBar = InpSwingStrength;
   datetime swingTime = iTime(_Symbol, PERIOD_CURRENT, checkBar);
   if(swingTime == lastProcessedSwingTime)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      UpdateDashboard(bid, atrVal, totalPL, ddPct, avgPrice, totalLots, fastEMA[1], slowEMA[1]);
      return;
   }

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double dcaMinDist = atrVal * InpDCADistATRMult;

   bool isSwingLow  = IsSwingLow(checkBar, InpSwingStrength);
   bool isSwingHigh = IsSwingHigh(checkBar, InpSwingStrength);

   if(!isSwingLow && !isSwingHigh)
   {
      UpdateDashboard(bid, atrVal, totalPL, ddPct, avgPrice, totalLots, fastEMA[1], slowEMA[1]);
      return;
   }

   lastProcessedSwingTime = swingTime;

   //--- === NO POSITION: First entry based on trend + swing ===
   if(dcaDirection == 0)
   {
      if(isSwingLow && trendDirection >= 0) // buy in uptrend or flat
      {
         double lots = InpBaseLot;
         double swingPrice = iLow(_Symbol, PERIOD_CURRENT, checkBar);

         if(trade.Buy(lots, _Symbol, ask, 0, 0,
               StringFormat("DCA L1 BUY @%.5f", swingPrice)))
         {
            dcaDirection = 1;
            dcaLayerCount = 1;
            dcaLastEntryPrice = ask;
            Print(StringFormat(">> DCA L1 BUY | Swing @%.5f | Entry: %.5f | Lots: %.2f",
                  swingPrice, ask, lots));
         }
      }
      else if(isSwingHigh && trendDirection <= 0) // sell in downtrend or flat
      {
         double lots = InpBaseLot;
         double swingPrice = iHigh(_Symbol, PERIOD_CURRENT, checkBar);

         if(trade.Sell(lots, _Symbol, bid, 0, 0,
               StringFormat("DCA L1 SELL @%.5f", swingPrice)))
         {
            dcaDirection = -1;
            dcaLayerCount = 1;
            dcaLastEntryPrice = bid;
            Print(StringFormat(">> DCA L1 SELL | Swing @%.5f | Entry: %.5f | Lots: %.2f",
                  swingPrice, bid, lots));
         }
      }
   }
   //--- === HAVE LONG POSITION: DCA on swing lows (price went lower = better avg) ===
   else if(dcaDirection == 1 && isSwingLow)
   {
      if(dcaLayerCount < InpMaxDCALayers)
      {
         //--- Only DCA if price is far enough below last entry
         if(dcaLastEntryPrice - ask >= dcaMinDist)
         {
            double lots = CalcDCALot();

            if(trade.Buy(lots, _Symbol, ask, 0, 0,
                  StringFormat("DCA L%d BUY", dcaLayerCount + 1)))
            {
               dcaLayerCount++;
               dcaLastEntryPrice = ask;
               Print(StringFormat(">> DCA L%d BUY | Entry: %.5f | Lots: %.2f | Total layers: %d",
                     dcaLayerCount, ask, lots, dcaLayerCount));
            }
         }
      }
   }
   //--- === HAVE SHORT POSITION: DCA on swing highs (price went higher = better avg) ===
   else if(dcaDirection == -1 && isSwingHigh)
   {
      if(dcaLayerCount < InpMaxDCALayers)
      {
         //--- Only DCA if price is far enough above last entry
         if(bid - dcaLastEntryPrice >= dcaMinDist)
         {
            double lots = CalcDCALot();

            if(trade.Sell(lots, _Symbol, bid, 0, 0,
                  StringFormat("DCA L%d SELL", dcaLayerCount + 1)))
            {
               dcaLayerCount++;
               dcaLastEntryPrice = bid;
               Print(StringFormat(">> DCA L%d SELL | Entry: %.5f | Lots: %.2f | Total layers: %d",
                     dcaLayerCount, bid, lots, dcaLayerCount));
            }
         }
      }
   }

   //--- Refresh DCA info after potential new entry
   GetDCAInfo(avgPrice, totalLots, posCount);
   UpdateDashboard(bid, atrVal, totalPL, ddPct, avgPrice, totalLots, fastEMA[1], slowEMA[1]);
}
//+------------------------------------------------------------------+
