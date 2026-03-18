//+------------------------------------------------------------------+
//|  Renko Reversal EA                                               |
//|  MQL5 port of Pine Script "Renko Reversal" strategy             |
//|  © Gotrade                                                       |
//|                                                                  |
//|  HOW IT WORKS:                                                   |
//|   LONG  ENTRY : N consecutive UP   bricks (renko direction up)  |
//|   LONG  EXIT  : N consecutive DOWN bricks (renko reversal)      |
//|   SHORT ENTRY : N consecutive DOWN bricks                       |
//|   SHORT EXIT  : N consecutive UP   bricks                       |
//|   EMERGENCY   : Crash stop (% from entry) + Portfolio stop      |
//+------------------------------------------------------------------+
#property copyright "© Gotrade"
#property description "Renko Reversal — simulates Renko bricks on standard OHLC bars"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

CTrade Trade;

//=== INPUTS ===================================================================

input group           "── Renko Brick Size ──────────────────────────────────"
input bool            UseAtrBrick    = true;    // Auto brick size (ATR-based)
input int             AtrPeriod      = 14;      // ATR period
input double          AtrMult        = 2.0;     // ATR multiplier  (brick = ATR × mult)
input double          FixedBrickSize = 10.0;    // Fixed brick size (when ATR OFF)

input group           "── Trade Direction ───────────────────────────────────"
input bool            AllowLong      = true;    // Allow Long  (buy on N up bricks)
input bool            AllowShort     = false;   // Allow Short (sell on N down bricks)

input group           "── Entry & Exit ──────────────────────────────────────"
input int             EntryBricks    = 2;       // N bricks to confirm entry & exit
input double          CrashStopPct   = 15.0;   // Crash stop: % from entry (emergency SL)

input group           "── Optional Filters ──────────────────────────────────"
input bool            UseEmaFilter   = true;    // EMA trend filter
input int             EmaPeriod      = 200;     // EMA period
input bool            UseBearFilter  = false;   // Bear regime filter (SMA 200)
input int             BearConsecBars = 10;      // Bars below SMA to confirm bear
input int             BearExitBars   = 5;       // Bars above SMA to clear bear
input bool            UseSession     = false;   // Only trade during session window
input string          SessionStart   = "08:00"; // Session start — server time HH:MM
input string          SessionEnd     = "17:00"; // Session end   — server time HH:MM

input group           "── Risk Management ───────────────────────────────────"
input bool            UseEquityPct     = true;   // Size as % of equity
input double          MarginEquityPct  = 0.2;    // Margin % of equity per trade
input double          FixedMarginAmt   = 2000.0; // Fixed margin (when % OFF)
input int             LeverageMult     = 1000;   // Leverage multiplier
input double          PortfolioStopPct = 50.0;   // Emergency stop: % loss from equity peak

input group           "── Martingale (⚠ High Risk) ──────────────────────────"
input bool            UseMartingale  = false;   // Enable Martingale (double on loss)
input int             MaxMartLevel   = 3;       // Max doubling levels (cap)

//=== GLOBAL STATE =============================================================

// Renko simulation state
double g_renkoHigh   = 0.0;
double g_renkoLow    = 0.0;
int    g_renkoDir    = 1;       // 1 = up-brick, -1 = down-brick
bool   g_renkoInited = false;

// Consecutive brick counters
int    g_consecUp   = 0;
int    g_consecDown = 0;

// Bear regime counters
int    g_barsBelow200 = 0;
int    g_barsAbove200 = 0;
bool   g_inBearRegime = false;

// Martingale state
int    g_martLevel  = 0;
double g_martMult   = 1.0;
int    g_lastDeals  = 0;    // tracks number of completed deals

// Equity high-water mark
double g_equityPeak = 0.0;

// Bar-processing guard — run logic once per closed bar only
datetime g_lastBarTime = 0;

// Indicator handles
int g_hATR = INVALID_HANDLE;
int g_hEMA = INVALID_HANDLE;
int g_hSMA = INVALID_HANDLE;

//=== INIT / DEINIT ============================================================

int OnInit()
{
   Trade.SetExpertMagicNumber(112233);
   Trade.SetDeviationInPoints(30);
   Trade.SetTypeFilling(ORDER_FILLING_IOC);

   g_hATR = iATR(_Symbol, PERIOD_CURRENT, AtrPeriod);
   g_hEMA = iMA(_Symbol,  PERIOD_CURRENT, EmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
   g_hSMA = iMA(_Symbol,  PERIOD_CURRENT, 200,       0, MODE_SMA, PRICE_CLOSE);

   if(g_hATR == INVALID_HANDLE || g_hEMA == INVALID_HANDLE || g_hSMA == INVALID_HANDLE)
   {
      Print("ERROR: Failed to create indicator handles");
      return INIT_FAILED;
   }

   g_equityPeak = AccountInfoDouble(ACCOUNT_EQUITY);
   Print("Renko Reversal EA initialised on ", _Symbol, " ", EnumToString(Period()));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(g_hATR != INVALID_HANDLE) IndicatorRelease(g_hATR);
   if(g_hEMA != INVALID_HANDLE) IndicatorRelease(g_hEMA);
   if(g_hSMA != INVALID_HANDLE) IndicatorRelease(g_hSMA);
}

//=== HELPER FUNCTIONS =========================================================

// Read a single value from an indicator buffer (shift=1 → last closed bar)
double IndVal(int handle, int shift = 1)
{
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(handle, 0, shift, 1, buf) <= 0) return 0.0;
   return buf[0];
}

// Parse "HH:MM" → total minutes since midnight
int ParseHHMM(const string s)
{
   int h = (int)StringToInteger(StringSubstr(s, 0, 2));
   int m = (int)StringToInteger(StringSubstr(s, 3, 2));
   return h * 60 + m;
}

bool IsInSession()
{
   if(!UseSession) return true;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   int cur   = dt.hour * 60 + dt.min;
   int start = ParseHHMM(SessionStart);
   int end   = ParseHHMM(SessionEnd);
   return (cur >= start && cur < end);
}

bool IsLong()
{
   if(!PositionSelect(_Symbol)) return false;
   return PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY &&
          PositionGetInteger(POSITION_MAGIC) == 112233;
}

bool IsShort()
{
   if(!PositionSelect(_Symbol)) return false;
   return PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_SELL &&
          PositionGetInteger(POSITION_MAGIC) == 112233;
}

double AvgEntry()
{
   if(!PositionSelect(_Symbol)) return 0.0;
   return PositionGetDouble(POSITION_PRICE_OPEN);
}

double OpenProfit()
{
   if(!PositionSelect(_Symbol)) return 0.0;
   return PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
}

// Lot calculation matching Pine Script:
//   effectiveMargin = equity * marginPct / 100   (or fixed amount)
//   lots = (effectiveMargin * leverage) / (close * contractSize)
double CalcLots(double price)
{
   double equity       = AccountInfoDouble(ACCOUNT_EQUITY);
   double safeEquity   = MathMax(equity, AccountInfoDouble(ACCOUNT_BALANCE) * 0.001);
   double margin       = UseEquityPct ? safeEquity * MarginEquityPct / 100.0 : FixedMarginAmt;
   double contractSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE);
   if(contractSize <= 0) contractSize = 1.0;

   double lots = (margin * LeverageMult) / MathMax(price * contractSize, 0.000001);

   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(lotStep <= 0) lotStep = 0.01;

   lots = MathFloor(lots / lotStep) * lotStep;
   lots = MathMax(lots, minLot);
   lots = MathMin(lots, maxLot);
   return NormalizeDouble(lots, 2);
}

void CloseAll(string comment)
{
   if(PositionSelect(_Symbol))
      Trade.PositionClose(_Symbol);
   Print("Position closed: ", comment);
}

//=== MARTINGALE TRACKER =======================================================
// Runs after each completed deal to update the doubling level.
void UpdateMartingale()
{
   if(!UseMartingale)
   {
      g_martLevel = 0;
      g_martMult  = 1.0;
      return;
   }

   HistorySelect(0, TimeCurrent());
   int totalDeals = (int)HistoryDealsTotal();
   if(totalDeals == g_lastDeals) return;

   // Walk backward to find the most recent closing deal for this EA
   for(int i = totalDeals - 1; i >= 0; i--)
   {
      ulong ticket = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(ticket, DEAL_MAGIC)  != 112233) continue;
      if(HistoryDealGetInteger(ticket, DEAL_ENTRY)  != DEAL_ENTRY_OUT) continue;

      double pnl = HistoryDealGetDouble(ticket, DEAL_PROFIT)
                 + HistoryDealGetDouble(ticket, DEAL_SWAP)
                 + HistoryDealGetDouble(ticket, DEAL_COMMISSION);
      if(pnl < 0)
         g_martLevel = MathMin(g_martLevel + 1, MaxMartLevel);
      else
         g_martLevel = 0;

      g_martMult = MathPow(2.0, (double)g_martLevel);
      break;
   }
   g_lastDeals = totalDeals;
}

//=== MAIN TICK ================================================================

void OnTick()
{
   // ── Guard: only process on a new completed bar ────────────────
   datetime barTime = iTime(_Symbol, PERIOD_CURRENT, 1);
   if(barTime == g_lastBarTime) return;
   g_lastBarTime = barTime;

   // ── Read last closed bar values ───────────────────────────────
   double closePrice = iClose(_Symbol, PERIOD_CURRENT, 1);
   double atrVal     = IndVal(g_hATR, 1);
   double emaVal     = IndVal(g_hEMA, 1);
   double smaVal     = IndVal(g_hSMA, 1);

   if(closePrice <= 0 || atrVal <= 0) return;

   // ── BRICK SIZE ────────────────────────────────────────────────
   double brickSize = UseAtrBrick ? atrVal * AtrMult : FixedBrickSize;
   if(brickSize <= 0) return;

   // ── RENKO SIMULATION ─────────────────────────────────────────
   // Initialise on first bar
   if(!g_renkoInited)
   {
      g_renkoHigh   = closePrice;
      g_renkoLow    = closePrice - brickSize;
      g_renkoDir    = 1;
      g_renkoInited = true;
   }

   bool newBrick = false;

   // New UP brick
   if(closePrice >= g_renkoHigh + brickSize)
   {
      int n       = (int)MathFloor((closePrice - g_renkoHigh) / brickSize);
      g_renkoHigh += brickSize * n;
      g_renkoLow   = g_renkoHigh - brickSize;
      g_renkoDir   = 1;
      newBrick     = true;
   }
   // New DOWN brick
   else if(closePrice <= g_renkoLow - brickSize)
   {
      int n      = (int)MathFloor((g_renkoLow - closePrice) / brickSize);
      g_renkoLow -= brickSize * n;
      g_renkoHigh = g_renkoLow + brickSize;
      g_renkoDir  = -1;
      newBrick    = true;
   }

   bool newUpBrick   = newBrick && g_renkoDir ==  1;
   bool newDownBrick = newBrick && g_renkoDir == -1;

   // Consecutive brick counters — reset when direction changes
   if(newUpBrick)   { g_consecUp++;   g_consecDown = 0; }
   if(newDownBrick) { g_consecDown++; g_consecUp   = 0; }

   // Signals fire at exactly the Nth brick (single-shot per run)
   bool longEntry  = (g_consecUp   == EntryBricks);
   bool shortEntry = (g_consecDown == EntryBricks);
   bool longExit   = (g_consecDown == EntryBricks);
   bool shortExit  = (g_consecUp   == EntryBricks);

   // ── OPTIONAL FILTERS ─────────────────────────────────────────
   // Bear regime tracker
   if(closePrice < smaVal) { g_barsBelow200++; g_barsAbove200 = 0; }
   else                    { g_barsAbove200++; g_barsBelow200 = 0; }
   if(g_barsBelow200 >= BearConsecBars) g_inBearRegime = true;
   if(g_barsAbove200 >= BearExitBars)   g_inBearRegime = false;
   bool bearBlock = UseBearFilter && g_inBearRegime;

   // EMA filter — long only above EMA, short only below EMA
   bool emaOkLong  = !UseEmaFilter || closePrice > emaVal;
   bool emaOkShort = !UseEmaFilter || closePrice < emaVal;

   bool inSession = IsInSession();

   // ── EQUITY PEAK & PORTFOLIO STOP ─────────────────────────────
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   g_equityPeak = MathMax(g_equityPeak, equity);
   double portfolioStopAmt = g_equityPeak * PortfolioStopPct / 100.0;

   // ── MARTINGALE ────────────────────────────────────────────────
   UpdateMartingale();
   double lots = CalcLots(closePrice) * g_martMult;

   // ── POSITION STATE ────────────────────────────────────────────
   bool   inLong   = IsLong();
   bool   inShort  = IsShort();
   double avgEntry = AvgEntry();

   // Crash stop levels (set as SL on entry; also checked here for redundancy)
   double longCrashStop  = avgEntry > 0 ? avgEntry * (1.0 - CrashStopPct / 100.0) : 0.0;
   double shortCrashStop = avgEntry > 0 ? avgEntry * (1.0 + CrashStopPct / 100.0) : 0.0;

   // ── LONG LOGIC ────────────────────────────────────────────────
   if(longEntry && emaOkLong && !bearBlock && inSession && AllowLong && !inLong && !inShort)
   {
      // Crash SL placed at entry — intrabar safety net
      double sl = NormalizeDouble(closePrice * (1.0 - CrashStopPct / 100.0),
                                  (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      string comment = StringFormat("BUY x%d%s", EntryBricks,
                                    g_martLevel > 0 ? StringFormat(" M x%.0f", g_martMult) : "");
      Trade.Buy(lots, _Symbol, 0, sl, 0, comment);
   }

   if(inLong)
   {
      // Primary exit: N consecutive down bricks = reversal confirmed
      if(longExit)
      {
         CloseAll(StringFormat("REVERSAL x%d", EntryBricks));
      }
      // Portfolio emergency: open loss exceeds peak-equity threshold
      else if(OpenProfit() <= -portfolioStopAmt)
      {
         CloseAll("PORTFOLIO STOP");
      }
      // Crash stop is handled by the SL set on order entry above.
      // Belt-and-suspenders: also check on bar close in case SL was rejected.
      else if(longCrashStop > 0 && closePrice <= longCrashStop)
      {
         CloseAll(StringFormat("CRASH >%.1f%%", CrashStopPct));
      }
   }

   // ── SHORT LOGIC ───────────────────────────────────────────────
   if(shortEntry && emaOkShort && inSession && AllowShort && !inShort && !inLong)
   {
      double sl = NormalizeDouble(closePrice * (1.0 + CrashStopPct / 100.0),
                                  (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      string comment = StringFormat("SELL x%d%s", EntryBricks,
                                    g_martLevel > 0 ? StringFormat(" M x%.0f", g_martMult) : "");
      Trade.Sell(lots, _Symbol, 0, sl, 0, comment);
   }

   if(inShort)
   {
      if(shortExit)
      {
         CloseAll(StringFormat("REVERSAL x%d", EntryBricks));
      }
      else if(OpenProfit() <= -portfolioStopAmt)
      {
         CloseAll("PORTFOLIO STOP");
      }
      else if(shortCrashStop > 0 && closePrice >= shortCrashStop)
      {
         CloseAll(StringFormat("CRASH >%.1f%%", CrashStopPct));
      }
   }
}

//=== OPTIONAL: TESTER PASS-THROUGH ===========================================
// Expose key state for Strategy Tester custom chart (optional — remove if unneeded)
double OnTester()
{
   // Return net profit as optimisation criterion
   return TesterStatistics(STAT_PROFIT);
}
