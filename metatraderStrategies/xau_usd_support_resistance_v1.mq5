//+------------------------------------------------------------------+
//| XAU/USD Support & Resistance EA V1                               |
//| Strategy:                                                        |
//|   - BUY at support levels                                        |
//|   - SELL at resistance levels                                    |
//|   - Close ALL when portfolio profit >= 10%                       |
//+------------------------------------------------------------------+
#property copyright "naelchris 2026"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

//--- Input parameters
input group "Strategy Settings"
input int    InpLookback        = 50;      // Bars to scan for S/R levels
input int    InpZoneWidth       = 3;       // Bars left/right for pivot detection
input double InpZonePips        = 50;      // S/R zone tolerance (points)
input int    InpMinTouches      = 2;       // Min touches to confirm S/R level
input double InpSRProximity     = 100;     // Max distance from S/R to enter (points)

input group "Risk Management"
input double InpLotSize         = 0.1;     // Lot Size
input double InpSLPoints        = 300;     // Stop Loss (points)
input double InpProfitTargetPct = 10.0;    // Portfolio Profit Target (%)
input int    InpMagicNumber     = 789012;  // Magic Number
input int    InpMaxPositions    = 3;       // Max open positions

input group "Filters"
input int    InpRSIPeriod       = 14;      // RSI Period
input int    InpRSIOverbought   = 70;      // RSI Overbought level
input int    InpRSIOversold     = 30;      // RSI Oversold level
input bool   InpUseRSIFilter    = true;    // Use RSI filter for entries
input int    InpATRPeriod       = 14;      // ATR Period (for dynamic SL)
input double InpATRSLMult       = 1.5;     // ATR SL Multiplier (0=use fixed SL)

input group "Dashboard"
input bool   InpShowDashboard   = true;    // Show Dashboard
input int    InpDashX           = 10;      // Dashboard X
input int    InpDashY           = 30;      // Dashboard Y

//--- Global variables
CTrade trade;
int handleRSI, handleATR;

double supportLevels[];
double resistanceLevels[];
int    supportTouches[];
int    resistanceTouches[];
int    numSupports = 0;
int    numResistances = 0;

double initialBalance = 0;

//+------------------------------------------------------------------+
//| Expert initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(10);
   trade.SetTypeFilling(ORDER_FILLING_IOC);

   handleRSI = iRSI(_Symbol, PERIOD_CURRENT, InpRSIPeriod, PRICE_CLOSE);
   handleATR = iATR(_Symbol, PERIOD_CURRENT, InpATRPeriod);

   if(handleRSI == INVALID_HANDLE || handleATR == INVALID_HANDLE)
   {
      Print("Error creating indicator handles");
      return INIT_FAILED;
   }

   initialBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   if(initialBalance <= 0)
      initialBalance = AccountInfoDouble(ACCOUNT_EQUITY);

   ArrayResize(supportLevels, 0);
   ArrayResize(resistanceLevels, 0);
   ArrayResize(supportTouches, 0);
   ArrayResize(resistanceTouches, 0);

   if(InpShowDashboard)
      CreateDashboard();

   Print(StringFormat("XAU S/R EA initialized | Balance: %.2f | Target: +%.1f%%",
         initialBalance, InpProfitTargetPct));

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(handleRSI);
   IndicatorRelease(handleATR);
   ObjectsDeleteAll(0, "XAUSR_");
}

//+------------------------------------------------------------------+
//| Detect pivot highs (resistance candidates)                       |
//+------------------------------------------------------------------+
bool IsPivotHigh(int bar, int leftBars, int rightBars)
{
   double h = iHigh(_Symbol, PERIOD_CURRENT, bar);
   for(int i = 1; i <= leftBars; i++)
      if(iHigh(_Symbol, PERIOD_CURRENT, bar + i) >= h) return false;
   for(int i = 1; i <= rightBars; i++)
      if(iHigh(_Symbol, PERIOD_CURRENT, bar - i) >= h) return false;
   return true;
}

//+------------------------------------------------------------------+
//| Detect pivot lows (support candidates)                           |
//+------------------------------------------------------------------+
bool IsPivotLow(int bar, int leftBars, int rightBars)
{
   double l = iLow(_Symbol, PERIOD_CURRENT, bar);
   for(int i = 1; i <= leftBars; i++)
      if(iLow(_Symbol, PERIOD_CURRENT, bar + i) <= l) return false;
   for(int i = 1; i <= rightBars; i++)
      if(iLow(_Symbol, PERIOD_CURRENT, bar - i) <= l) return false;
   return true;
}

//+------------------------------------------------------------------+
//| Scan and build support/resistance levels                         |
//+------------------------------------------------------------------+
void ScanSRLevels()
{
   numSupports = 0;
   numResistances = 0;
   ArrayResize(supportLevels, 0);
   ArrayResize(resistanceLevels, 0);
   ArrayResize(supportTouches, 0);
   ArrayResize(resistanceTouches, 0);

   double zoneTol = InpZonePips * _Point;

   //--- Collect pivot highs and lows
   double pivotHighs[];
   double pivotLows[];
   ArrayResize(pivotHighs, 0);
   ArrayResize(pivotLows, 0);

   for(int bar = InpZoneWidth; bar < InpLookback - InpZoneWidth; bar++)
   {
      if(IsPivotHigh(bar, InpZoneWidth, InpZoneWidth))
      {
         int sz = ArraySize(pivotHighs);
         ArrayResize(pivotHighs, sz + 1);
         pivotHighs[sz] = iHigh(_Symbol, PERIOD_CURRENT, bar);
      }
      if(IsPivotLow(bar, InpZoneWidth, InpZoneWidth))
      {
         int sz = ArraySize(pivotLows);
         ArrayResize(pivotLows, sz + 1);
         pivotLows[sz] = iLow(_Symbol, PERIOD_CURRENT, bar);
      }
   }

   //--- Cluster pivot highs into resistance levels
   ClusterLevels(pivotHighs, resistanceLevels, resistanceTouches, zoneTol);
   numResistances = ArraySize(resistanceLevels);

   //--- Cluster pivot lows into support levels
   ClusterLevels(pivotLows, supportLevels, supportTouches, zoneTol);
   numSupports = ArraySize(supportLevels);

   //--- Draw S/R lines on chart
   DrawSRLines();
}

//+------------------------------------------------------------------+
//| Cluster nearby price levels into zones                           |
//+------------------------------------------------------------------+
void ClusterLevels(double &pivots[], double &levels[], int &touches[], double tolerance)
{
   int pivotCount = ArraySize(pivots);
   if(pivotCount == 0) return;

   //--- Sort pivots ascending
   ArraySort(pivots);

   //--- Group nearby pivots
   double clusterSum = pivots[0];
   int clusterCount = 1;

   for(int i = 1; i < pivotCount; i++)
   {
      double clusterAvg = clusterSum / clusterCount;
      if(MathAbs(pivots[i] - clusterAvg) <= tolerance)
      {
         clusterSum += pivots[i];
         clusterCount++;
      }
      else
      {
         //--- Save previous cluster if enough touches
         if(clusterCount >= InpMinTouches)
         {
            int sz = ArraySize(levels);
            ArrayResize(levels, sz + 1);
            ArrayResize(touches, sz + 1);
            levels[sz] = clusterSum / clusterCount;
            touches[sz] = clusterCount;
         }
         clusterSum = pivots[i];
         clusterCount = 1;
      }
   }

   //--- Save last cluster
   if(clusterCount >= InpMinTouches)
   {
      int sz = ArraySize(levels);
      ArrayResize(levels, sz + 1);
      ArrayResize(touches, sz + 1);
      levels[sz] = clusterSum / clusterCount;
      touches[sz] = clusterCount;
   }
}

//+------------------------------------------------------------------+
//| Find nearest support below price                                 |
//+------------------------------------------------------------------+
double FindNearestSupport(double price)
{
   double nearest = 0;
   double minDist = DBL_MAX;

   for(int i = 0; i < numSupports; i++)
   {
      if(supportLevels[i] < price)
      {
         double dist = price - supportLevels[i];
         if(dist < minDist)
         {
            minDist = dist;
            nearest = supportLevels[i];
         }
      }
   }
   return nearest;
}

//+------------------------------------------------------------------+
//| Find nearest resistance above price                              |
//+------------------------------------------------------------------+
double FindNearestResistance(double price)
{
   double nearest = 0;
   double minDist = DBL_MAX;

   for(int i = 0; i < numResistances; i++)
   {
      if(resistanceLevels[i] > price)
      {
         double dist = resistanceLevels[i] - price;
         if(dist < minDist)
         {
            minDist = dist;
            nearest = resistanceLevels[i];
         }
      }
   }
   return nearest;
}

//+------------------------------------------------------------------+
//| Count positions for this EA                                      |
//+------------------------------------------------------------------+
int CountMyPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol)
         if(PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
            count++;
   }
   return count;
}

//+------------------------------------------------------------------+
//| Get total unrealized profit for this EA                          |
//+------------------------------------------------------------------+
double GetTotalProfit()
{
   double profit = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol)
         if(PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
            profit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }
   return profit;
}

//+------------------------------------------------------------------+
//| Close all EA positions                                           |
//+------------------------------------------------------------------+
void CloseAllPositions()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol)
      {
         if(PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
         {
            ulong ticket = PositionGetInteger(POSITION_TICKET);
            trade.PositionClose(ticket);
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Draw support/resistance lines                                    |
//+------------------------------------------------------------------+
void DrawSRLines()
{
   ObjectsDeleteAll(0, "XAUSR_LINE_");

   for(int i = 0; i < numSupports; i++)
   {
      string name = StringFormat("XAUSR_LINE_S%d", i);
      CreateHLine(name, supportLevels[i], clrDodgerBlue, STYLE_SOLID, 2);
   }
   for(int i = 0; i < numResistances; i++)
   {
      string name = StringFormat("XAUSR_LINE_R%d", i);
      CreateHLine(name, resistanceLevels[i], clrOrangeRed, STYLE_SOLID, 2);
   }
}

//+------------------------------------------------------------------+
//| Create horizontal line                                           |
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
//| Create Dashboard background                                      |
//+------------------------------------------------------------------+
void CreateDashboard()
{
   string name = "XAUSR_DASH_BG";
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, InpDashX);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, InpDashY);
      ObjectSetInteger(0, name, OBJPROP_XSIZE, 280);
      ObjectSetInteger(0, name, OBJPROP_YSIZE, 320);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, clrWhiteSmoke);
      ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrGray);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
   }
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
//| Update dashboard                                                 |
//+------------------------------------------------------------------+
void UpdateDashboard(double bid, double nearSup, double nearRes,
                     double rsiVal, double atrVal, double totalProfit,
                     double profitPct)
{
   if(!InpShowDashboard) return;

   int row = 0;
   int x = InpDashX + 5;
   int y = InpDashY + 5;
   int lineH = 20;

   DashLabel("XAUSR_D01", x, y + lineH * row++,
             "=== XAU S/R EA V1 ===", clrNavy);

   DashLabel("XAUSR_D02", x, y + lineH * row++,
             StringFormat("Price: %.2f", bid), clrBlack);

   DashLabel("XAUSR_D03", x, y + lineH * row++,
             StringFormat("Support:  %.2f", nearSup),
             nearSup > 0 ? clrDodgerBlue : clrGray);

   DashLabel("XAUSR_D04", x, y + lineH * row++,
             StringFormat("Resist:   %.2f", nearRes),
             nearRes > 0 ? clrOrangeRed : clrGray);

   DashLabel("XAUSR_D05", x, y + lineH * row++,
             StringFormat("S Levels: %d | R Levels: %d", numSupports, numResistances),
             clrBlack);

   DashLabel("XAUSR_D06", x, y + lineH * row++,
             StringFormat("RSI(14): %.1f", rsiVal),
             rsiVal > InpRSIOverbought ? clrRed : rsiVal < InpRSIOversold ? clrGreen : clrBlack);

   DashLabel("XAUSR_D07", x, y + lineH * row++,
             StringFormat("ATR(14): %.2f", atrVal), clrBlack);

   DashLabel("XAUSR_D08", x, y + lineH * row++,
             StringFormat("Positions: %d / %d", CountMyPositions(), InpMaxPositions),
             clrBlack);

   DashLabel("XAUSR_D09", x, y + lineH * row++,
             StringFormat("Balance: %.2f", initialBalance), clrBlack);

   DashLabel("XAUSR_D10", x, y + lineH * row++,
             StringFormat("Float P/L: %.2f", totalProfit),
             totalProfit >= 0 ? clrGreen : clrRed);

   DashLabel("XAUSR_D11", x, y + lineH * row++,
             StringFormat("Profit: %.2f%%  Target: %.1f%%", profitPct, InpProfitTargetPct),
             profitPct >= InpProfitTargetPct ? clrGreen : profitPct >= 0 ? clrDarkGreen : clrRed);

   //--- Progress bar text
   double progress = MathMin(profitPct / InpProfitTargetPct * 100.0, 100.0);
   if(progress < 0) progress = 0;
   string bar = "";
   int filled = (int)(progress / 5.0);
   for(int i = 0; i < 20; i++)
      bar += (i < filled) ? "|" : ".";
   DashLabel("XAUSR_D12", x, y + lineH * row++,
             StringFormat("[%s] %.0f%%", bar, progress),
             profitPct >= InpProfitTargetPct ? clrGreen : clrBlack);

   DashLabel("XAUSR_D13", x, y + lineH * row++,
             StringFormat("Equity: %.2f", AccountInfoDouble(ACCOUNT_EQUITY)),
             clrBlack);

   DashLabel("XAUSR_D14", x, y + lineH * row++,
             StringFormat("Lot: %.2f | SL: %.0f pts", InpLotSize, InpSLPoints),
             clrGray);

   ChartRedraw();
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   //--- Check portfolio profit target EVERY tick
   double totalProfit = GetTotalProfit();
   double currentBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   //--- Use realized + unrealized for target check
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double profitPct = ((equity - initialBalance) / initialBalance) * 100.0;

   if(profitPct >= InpProfitTargetPct && CountMyPositions() > 0)
   {
      Print(StringFormat("*** PROFIT TARGET HIT: %.2f%% >= %.1f%% | Closing all positions ***",
            profitPct, InpProfitTargetPct));
      CloseAllPositions();

      //--- Reset balance baseline after hitting target
      initialBalance = AccountInfoDouble(ACCOUNT_BALANCE);
      Print(StringFormat("New balance baseline: %.2f", initialBalance));
      return;
   }

   //--- Process signals only on new bar
   static datetime lastBarTime = 0;
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   bool isNewBar = (currentBarTime != lastBarTime);
   if(!isNewBar)
   {
      //--- Still update dashboard every few ticks
      double rsiD[], atrD[];
      ArraySetAsSeries(rsiD, true);
      ArraySetAsSeries(atrD, true);
      if(CopyBuffer(handleRSI, 0, 0, 2, rsiD) >= 2 && CopyBuffer(handleATR, 0, 0, 2, atrD) >= 2)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         UpdateDashboard(bid, FindNearestSupport(bid), FindNearestResistance(bid),
                        rsiD[0], atrD[0], totalProfit, profitPct);
      }
      return;
   }
   lastBarTime = currentBarTime;

   //--- Get indicators
   double rsi[], atr[];
   ArraySetAsSeries(rsi, true);
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(handleRSI, 0, 0, 3, rsi) < 3) return;
   if(CopyBuffer(handleATR, 0, 0, 3, atr) < 3) return;

   //--- Rescan S/R levels every new bar
   ScanSRLevels();

   //--- Current price
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double close1 = iClose(_Symbol, PERIOD_CURRENT, 1);

   //--- Find nearest levels
   double nearestSupport    = FindNearestSupport(bid);
   double nearestResistance = FindNearestResistance(bid);

   //--- Calculate proximity
   double proxLimit = InpSRProximity * _Point;
   double slPoints  = InpSLPoints * _Point;

   //--- Dynamic SL using ATR if enabled
   if(InpATRSLMult > 0)
      slPoints = atr[1] * InpATRSLMult;

   //--- Check if we can open more positions
   bool canOpen = (CountMyPositions() < InpMaxPositions);

   //--- BUY at support: price near support and bouncing up
   if(canOpen && nearestSupport > 0)
   {
      double distToSupport = bid - nearestSupport;

      if(distToSupport >= 0 && distToSupport <= proxLimit)
      {
         //--- Confirm bounce: close above support and bullish candle
         bool isBounce = (close1 > nearestSupport) &&
                         (iClose(_Symbol, PERIOD_CURRENT, 1) > iOpen(_Symbol, PERIOD_CURRENT, 1));

         //--- RSI filter: not overbought
         bool rsiOk = !InpUseRSIFilter || (rsi[1] < InpRSIOverbought);

         if(isBounce && rsiOk)
         {
            double sl = NormalizeDouble(ask - slPoints, _Digits);
            double tp = NormalizeDouble(nearestResistance > 0 ? nearestResistance : ask + slPoints * 2, _Digits);

            if(!trade.Buy(InpLotSize, _Symbol, ask, sl, tp, StringFormat("S/R BUY @Sup %.2f", nearestSupport)))
               Print("Buy failed: ", GetLastError());
            else
               Print(StringFormat("BUY @Support %.2f | Entry: %.2f | SL: %.2f | TP: %.2f",
                     nearestSupport, ask, sl, tp));
         }
      }
   }

   //--- SELL at resistance: price near resistance and rejecting down
   if(canOpen && nearestResistance > 0)
   {
      double distToResistance = nearestResistance - bid;

      if(distToResistance >= 0 && distToResistance <= proxLimit)
      {
         //--- Confirm rejection: close below resistance and bearish candle
         bool isReject = (close1 < nearestResistance) &&
                         (iClose(_Symbol, PERIOD_CURRENT, 1) < iOpen(_Symbol, PERIOD_CURRENT, 1));

         //--- RSI filter: not oversold
         bool rsiOk = !InpUseRSIFilter || (rsi[1] > InpRSIOversold);

         if(isReject && rsiOk)
         {
            double sl = NormalizeDouble(bid + slPoints, _Digits);
            double tp = NormalizeDouble(nearestSupport > 0 ? nearestSupport : bid - slPoints * 2, _Digits);

            if(!trade.Sell(InpLotSize, _Symbol, bid, sl, tp, StringFormat("S/R SELL @Res %.2f", nearestResistance)))
               Print("Sell failed: ", GetLastError());
            else
               Print(StringFormat("SELL @Resistance %.2f | Entry: %.2f | SL: %.2f | TP: %.2f",
                     nearestResistance, bid, sl, tp));
         }
      }
   }

   //--- Update dashboard
   UpdateDashboard(bid, nearestSupport, nearestResistance,
                   rsi[1], atr[1], totalProfit, profitPct);
}
//+------------------------------------------------------------------+
