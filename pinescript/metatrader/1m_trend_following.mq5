//+------------------------------------------------------------------+
//|  1M Rectangle Scalping Strategy                                   |
//|                                                                    |
//|  Strategy:                                                         |
//|  1. Direction filter via EMA on setup TF                          |
//|     - Close > EMA → bullish (hunt lows)                           |
//|     - Close < EMA → bearish (hunt highs)                          |
//|  2. Detect WEAKNESS candle on setup TF:                           |
//|     - Bearish: wick above swing high, close back below it         |
//|     - Bullish: wick below swing low,  close back above it         |
//|  3. Rectangle = candle close → candle extreme (high or low)       |
//|  4. Entry on 1-min: close outside the rectangle                   |
//|     - Short: 1-min close < rect bottom                            |
//|     - Long:  1-min close > rect top                               |
//|  5. SL beyond rect extreme, TP = MinRR × risk distance            |
//+------------------------------------------------------------------+
#property copyright ""
#property version   "1.00"

#include <Trade\Trade.mqh>

//--- Inputs
input ENUM_TIMEFRAMES SetupTF      = PERIOD_M15;  // Setup timeframe
input int             EMA_Period   = 200;          // EMA period (50 or 200)
input int             SwingLookback = 10;          // Bars back for swing detection
input double          RiskPercent  = 1.0;          // Account risk % per trade
input double          MinRR        = 3.0;          // Min reward:risk ratio
input double          SL_Buffer    = 3.0;          // SL extra buffer in points
input bool            TradeAsian   = true;         // Trade Asian session (00-08 UTC)
input bool            TradeLondon  = true;         // Trade London session (07-16 UTC)
input bool            TradeNewYork = true;         // Trade New York session (13-21 UTC)
input bool            DrawZone     = true;         // Visualise zone rectangle on chart
input color           ZoneBullColor = clrLimeGreen; // Bullish zone colour
input color           ZoneBearColor = clrTomato;    // Bearish zone colour

//--- Trade object
CTrade trade;

//--- EMA handle
int emaHandle = INVALID_HANDLE;

//--- Zone state
bool     zoneActive    = false;
bool     zoneBearish   = false;  // true = short setup
double   zoneHigh      = 0.0;
double   zoneLow       = 0.0;
datetime zoneCreatedAt = 0;
string   zoneRectName  = "";

//--- Bar timestamps (prevent re-processing same bar)
datetime lastM1Bar    = 0;
datetime lastSetupBar = 0;

//+------------------------------------------------------------------+
int OnInit()
{
   emaHandle = iMA(_Symbol, SetupTF, EMA_Period, 0, MODE_EMA, PRICE_CLOSE);
   if(emaHandle == INVALID_HANDLE)
   {
      Print("ERROR: could not create EMA handle");
      return INIT_FAILED;
   }

   trade.SetExpertMagicNumber(202501);
   trade.SetDeviationInPoints(10);

   ResetZone();
   PrintFormat("EA ready | TF=%s | EMA=%d | RR=%.1f:1",
               EnumToString(SetupTF), EMA_Period, MinRR);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(emaHandle);
   DeleteRect();
}

//+------------------------------------------------------------------+
void OnTick()
{
   datetime curM1 = iTime(_Symbol, PERIOD_M1, 0);
   if(curM1 == lastM1Bar) return;
   lastM1Bar = curM1;

   if(!IsValidSession()) return;

   ScanForSetup();

   if(zoneActive && PositionsTotal() == 0)
      CheckEntry();
}

//+------------------------------------------------------------------+
bool IsValidSession()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   int h = dt.hour;

   bool asian   = (h >= 0  && h < 8);
   bool london  = (h >= 7  && h < 16);
   bool newyork = (h >= 13 && h < 21);

   return (TradeAsian   && asian)
       || (TradeLondon  && london)
       || (TradeNewYork && newyork);
}

//+------------------------------------------------------------------+
double GetEMA(int shift)
{
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(emaHandle, 0, shift, 1, buf) <= 0) return 0.0;
   return buf[0];
}

//+------------------------------------------------------------------+
//| Scan the setup TF for a weakness/liquidity-sweep candle           |
//+------------------------------------------------------------------+
void ScanForSetup()
{
   datetime barTime = iTime(_Symbol, SetupTF, 0);
   if(barTime == lastSetupBar) return;
   lastSetupBar = barTime;

   // Last CLOSED candle on setup TF
   double hi    = iHigh (_Symbol, SetupTF, 1);
   double lo    = iLow  (_Symbol, SetupTF, 1);
   double cl    = iClose(_Symbol, SetupTF, 1);
   double ema   = GetEMA(1);

   if(ema == 0.0) return;

   // Build swing high / low from the preceding bars
   double swHigh = 0.0;
   double swLow  = DBL_MAX;
   int    limit  = SwingLookback + 1;
   for(int i = 2; i <= limit; i++)
   {
      double h = iHigh(_Symbol, SetupTF, i);
      double l = iLow (_Symbol, SetupTF, i);
      if(h > swHigh) swHigh = h;
      if(l < swLow)  swLow  = l;
   }

   // ---- BEARISH setup ----
   // Close < EMA  AND  wick swept swing high  AND  closed back below it
   if(cl < ema && hi > swHigh && cl < swHigh)
   {
      if(zoneActive && zoneBearish) return;  // Already waiting on a bear zone
      ResetZone();
      zoneActive    = true;
      zoneBearish   = true;
      zoneHigh      = hi;    // Wick high = top of rectangle
      zoneLow       = cl;    // Close     = bottom of rectangle
      zoneCreatedAt = TimeCurrent();
      DrawRect();
      PrintFormat("BEAR zone: [%.5f - %.5f]  EMA=%.5f  SwingH=%.5f",
                  zoneLow, zoneHigh, ema, swHigh);
      return;
   }

   // ---- BULLISH setup ----
   // Close > EMA  AND  wick swept swing low  AND  closed back above it
   if(cl > ema && lo < swLow && cl > swLow)
   {
      if(zoneActive && !zoneBearish) return; // Already waiting on a bull zone
      ResetZone();
      zoneActive    = true;
      zoneBearish   = false;
      zoneHigh      = cl;    // Close   = top of rectangle
      zoneLow       = lo;    // Wick low = bottom of rectangle
      zoneCreatedAt = TimeCurrent();
      DrawRect();
      PrintFormat("BULL zone: [%.5f - %.5f]  EMA=%.5f  SwingL=%.5f",
                  zoneLow, zoneHigh, ema, swLow);
   }
}

//+------------------------------------------------------------------+
//| Check for a 1-min entry trigger                                   |
//+------------------------------------------------------------------+
void CheckEntry()
{
   double c1  = iClose(_Symbol, PERIOD_M1, 1);  // Last closed 1-min candle
   double pt  = _Point;
   double buf = SL_Buffer * pt;

   // Expire zone after 4 setup-TF bars
   if((int)(TimeCurrent() - zoneCreatedAt) > PeriodSeconds(SetupTF) * 4)
   {
      InvalidateZone("expired");
      return;
   }

   // Invalidate if price blows through the zone without a clean signal
   if(zoneBearish  && c1 > zoneHigh + buf) { InvalidateZone("price broke above bear zone"); return; }
   if(!zoneBearish && c1 < zoneLow  - buf) { InvalidateZone("price broke below bull zone"); return; }

   // ---- SHORT trigger: 1-min close below rectangle bottom ----
   if(zoneBearish && c1 < zoneLow)
   {
      double entry   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl      = zoneHigh + buf;
      double riskPts = sl - entry;
      if(riskPts <= 0.0) return;

      double tp   = entry - riskPts * MinRR;
      double lots = CalcLots(riskPts);
      if(lots <= 0.0) return;

      if(trade.Sell(lots, _Symbol, entry, sl, tp, "1MRect-Short"))
      {
         PrintFormat("SHORT: entry=%.5f  SL=%.5f  TP=%.5f  lots=%.2f  RR=%.1f:1",
                     entry, sl, tp, lots, MinRR);
         InvalidateZone("trade opened");
      }
   }

   // ---- LONG trigger: 1-min close above rectangle top ----
   if(!zoneBearish && c1 > zoneHigh)
   {
      double entry   = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double sl      = zoneLow - buf;
      double riskPts = entry - sl;
      if(riskPts <= 0.0) return;

      double tp   = entry + riskPts * MinRR;
      double lots = CalcLots(riskPts);
      if(lots <= 0.0) return;

      if(trade.Buy(lots, _Symbol, entry, sl, tp, "1MRect-Long"))
      {
         PrintFormat("LONG:  entry=%.5f  SL=%.5f  TP=%.5f  lots=%.2f  RR=%.1f:1",
                     entry, sl, tp, lots, MinRR);
         InvalidateZone("trade opened");
      }
   }
}

//+------------------------------------------------------------------+
//| Risk-based lot size calculation                                   |
//+------------------------------------------------------------------+
double CalcLots(double riskInPrice)
{
   double balance    = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskAmt    = balance * RiskPercent / 100.0;
   double tickVal    = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSz     = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double lotStep    = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double minLot     = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot     = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);

   if(tickVal == 0.0 || tickSz == 0.0 || riskInPrice == 0.0)
      return minLot;

   double riskPerLot = (riskInPrice / tickSz) * tickVal;
   if(riskPerLot == 0.0) return minLot;

   double lots = riskAmt / riskPerLot;
   lots = MathFloor(lots / lotStep) * lotStep;
   lots = MathMax(minLot, MathMin(maxLot, lots));
   return lots;
}

//+------------------------------------------------------------------+
//| Draw the zone rectangle on the chart                              |
//+------------------------------------------------------------------+
void DrawRect()
{
   if(!DrawZone) return;
   DeleteRect();

   zoneRectName = "1MRect_" + IntegerToString((int)GetTickCount());
   color clr    = zoneBearish ? ZoneBearColor : ZoneBullColor;

   datetime t1  = iTime(_Symbol, SetupTF, 1);
   datetime t2  = t1 + (datetime)(PeriodSeconds(SetupTF) * 8);

   ObjectCreate(0, zoneRectName, OBJ_RECTANGLE, 0, t1, zoneHigh, t2, zoneLow);
   ObjectSetInteger(0, zoneRectName, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, zoneRectName, OBJPROP_STYLE,      STYLE_DASH);
   ObjectSetInteger(0, zoneRectName, OBJPROP_WIDTH,      1);
   ObjectSetInteger(0, zoneRectName, OBJPROP_FILL,       true);
   ObjectSetInteger(0, zoneRectName, OBJPROP_BACK,       true);
   ObjectSetInteger(0, zoneRectName, OBJPROP_SELECTABLE, false);
   ChartRedraw(0);
}

//+------------------------------------------------------------------+
void DeleteRect()
{
   if(zoneRectName != "")
   {
      ObjectDelete(0, zoneRectName);
      zoneRectName = "";
      ChartRedraw(0);
   }
}

//+------------------------------------------------------------------+
void InvalidateZone(const string reason)
{
   PrintFormat("Zone invalidated: %s", reason);
   DeleteRect();
   ResetZone();
}

//+------------------------------------------------------------------+
void ResetZone()
{
   zoneActive    = false;
   zoneBearish   = false;
   zoneHigh      = 0.0;
   zoneLow       = 0.0;
   zoneCreatedAt = 0;
   zoneRectName  = "";
}
//+------------------------------------------------------------------+
