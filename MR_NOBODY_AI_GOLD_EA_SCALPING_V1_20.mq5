//+------------------------------------------------------------------+
//| MR_NOBODY_AI_GOLD_EA_FIXED.mq5                                   |
//| Matching signal logic with MR_NOBODY_AI_GOLD_INDICATOR_FIXED    |
//| Scalping upgrade: M5 momentum + M15/H1 trend. Trading OFF.       |
//+------------------------------------------------------------------+
#property strict
#property version "1.20"
#include <Trade/Trade.mqh>
CTrade trade;

input ENUM_TIMEFRAMES EntryTF=PERIOD_M5;
input ENUM_TIMEFRAMES ConfirmTF1=PERIOD_M15;
input ENUM_TIMEFRAMES ConfirmTF2=PERIOD_H1;
input bool ScalpingMode=true;
input int ScalpEMA=9;
input int FastEMA=20;
input int SlowEMA=50;
input int TrendFastEMA=50;
input int TrendSlowEMA=200;
input int RSIPeriod=14;
input double BuyRSI=52.0;
input double SellRSI=48.0;
input double BuyRSIMax=68.0;
input double SellRSIMin=32.0;
input bool UseADXFilter=true;
input int ADXPeriod=14;
input double MinADX=16.0;
input double MaxSignalCandleATR=2.5;
input int MACDFast=12;
input int MACDSlow=26;
input int MACDSignal=9;
input int ATRPeriod=14;
input bool UseSpreadFilter=true;
input int MaxSpreadPoints=100;
input double RiskPercent=1.0;
input double DailyLossLimitPercent=2.0;
input double SL_ATR=1.8;
input double TP_RiskReward=1.5;
input int SlippagePoints=30;
input ulong MagicNumber=26122901;
input bool UseBreakEven=true;
input double BreakEvenAtR=1.0;
input int BreakEvenOffsetPoints=10;
input bool UseTrailing=true;
input double TrailStartR=1.5;
input double TrailATR=1.2;
input bool EnableTrading=false;
input bool OnePositionOnly=true;
input bool RequireXAUUSD=true;

int hScalp=INVALID_HANDLE,hFast=INVALID_HANDLE,hSlow=INVALID_HANDLE,hRSI=INVALID_HANDLE,hMACD=INVALID_HANDLE,hATR=INVALID_HANDLE,hADX=INVALID_HANDLE;
int h15Fast=INVALID_HANDLE,h15Slow=INVALID_HANDLE,hH1Fast=INVALID_HANDLE,hH1Slow=INVALID_HANDLE;
datetime lastEntryBar=0;
double dayStartEquity=0.0;
string statusText="INITIALIZING";
string gvPrefix="MRNOBODY_GOLD_";

bool IsGoldSymbol()
{
   string s=_Symbol; StringToUpper(s);
   return (StringFind(s,"XAUUSD")>=0);
}
bool ReadValue(const int handle,const int buffer,const int shift,double &value)
{
   double a[1];
   if(handle==INVALID_HANDLE || CopyBuffer(handle,buffer,shift,1,a)!=1) return false;
   value=a[0];
   return MathIsValidNumber(value);
}
int ServerDateKey(const datetime t)
{
   MqlDateTime d; TimeToStruct(t,d);
   return d.year*10000+d.mon*100+d.day;
}
string AccountKey()
{
   return gvPrefix+IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN))+"_"+
          IntegerToString((long)MagicNumber)+"_";
}
string DayEquityKey()
{
   return AccountKey()+"DAY_"+IntegerToString(ServerDateKey(TimeCurrent()));
}
void EnsureDailyBaseline()
{
   string key=DayEquityKey();
   if(!GlobalVariableCheck(key))
      GlobalVariableSet(key,AccountInfoDouble(ACCOUNT_EQUITY));
   dayStartEquity=GlobalVariableGet(key);
}
bool DailyLossLimitReached()
{
   EnsureDailyBaseline();
   if(dayStartEquity<=0.0) return true;
   double equity=AccountInfoDouble(ACCOUNT_EQUITY);
   double lossPercent=(dayStartEquity-equity)/dayStartEquity*100.0;
   return (lossPercent>=DailyLossLimitPercent);
}
bool GetTrend(const int fastHandle,const int slowHandle,const ENUM_TIMEFRAMES tf,
              const datetime entryOpen,int &trend)
{
   trend=0;
   int shift=iBarShift(_Symbol,tf,entryOpen,false);
   if(shift<0) return false;
   datetime tfOpen=iTime(_Symbol,tf,shift);
   int tfSeconds=PeriodSeconds(tf),entrySeconds=PeriodSeconds(EntryTF);
   if(tfOpen==0 || tfSeconds<=0 || entrySeconds<=0) return false;
   if(tfOpen+tfSeconds>entryOpen+entrySeconds) shift++;
   double f,s;
   if(!ReadValue(fastHandle,0,shift,f) || !ReadValue(slowHandle,0,shift,s)) return false;
   if(f>s) trend=1; else if(f<s) trend=-1;
   return true;
}
bool GetClosedBarSpread(int &barSpread)
{
   MqlRates rates[1];
   if(CopyRates(_Symbol,EntryTF,1,1,rates)!=1) return false;
   barSpread=(int)rates[0].spread;
   return true;
}
bool GetSignal(int &signal,double &atrValue,string &reason)
{
   signal=0; reason="WAIT: no setup";
   double scalp,fast,slow,rsi,macdMain,macdSignal,atr,adx=0.0;
   if(!ReadValue(hScalp,0,1,scalp) || !ReadValue(hFast,0,1,fast) ||
      !ReadValue(hSlow,0,1,slow) || !ReadValue(hRSI,0,1,rsi) ||
      !ReadValue(hMACD,0,1,macdMain) || !ReadValue(hMACD,1,1,macdSignal) ||
      !ReadValue(hATR,0,1,atr))
   { reason="WAIT: indicator history not ready"; return false; }
   if(UseADXFilter && (!ReadValue(hADX,0,1,adx) || adx<MinADX))
   { reason="WAIT: ADX momentum too weak"; return true; }

   datetime entryOpen=iTime(_Symbol,EntryTF,1);
   if(entryOpen==0) { reason="WAIT: candle data unavailable"; return false; }
   int trend15=0,trendH1=0;
   if(!GetTrend(h15Fast,h15Slow,ConfirmTF1,entryOpen,trend15) ||
      !GetTrend(hH1Fast,hH1Slow,ConfirmTF2,entryOpen,trendH1))
   { reason="WAIT: higher timeframe history not ready"; return false; }

   int spread=0;
   if(!GetClosedBarSpread(spread)) { reason="WAIT: spread history unavailable"; return false; }
   if(UseSpreadFilter && spread>MaxSpreadPoints)
   { reason="WAIT: closed candle spread too high"; return true; }

   double barOpen=iOpen(_Symbol,EntryTF,1);
   double barClose=iClose(_Symbol,EntryTF,1);
   double barHigh=iHigh(_Symbol,EntryTF,1);
   double barLow=iLow(_Symbol,EntryTF,1);
   double candleRange=barHigh-barLow;
   if(atr<=0.0) { reason="WAIT: ATR invalid"; return true; }
   if(ScalpingMode && candleRange>atr*MaxSignalCandleATR)
   { reason="WAIT: signal candle too large / avoid chasing"; return true; }

   // M5 scalp trigger uses EMA9/20/50 alignment and a closed-candle momentum close.
   bool bullishMomentum=ScalpingMode ?
      (scalp>fast && fast>slow && barClose>scalp && barClose>barOpen) :
      (fast>slow && barClose>fast && barClose>barOpen);
   bool bearishMomentum=ScalpingMode ?
      (scalp<fast && fast<slow && barClose<scalp && barClose<barOpen) :
      (fast<slow && barClose<fast && barClose<barOpen);
   bool buy=(trend15>0 && trendH1>0 && bullishMomentum &&
             rsi>=BuyRSI && rsi<=BuyRSIMax && macdMain>macdSignal);
   bool sell=(trend15<0 && trendH1<0 && bearishMomentum &&
              rsi<=SellRSI && rsi>=SellRSIMin && macdMain<macdSignal);
   atrValue=atr;
   if(buy) { signal=1; reason="SCALP BUY: EMA9/20/50 + M15/H1 + RSI/MACD"; }
   else if(sell) { signal=-1; reason="SCALP SELL: EMA9/20/50 + M15/H1 + RSI/MACD"; }
   else reason="WAIT: conditions not aligned";
   return true;
}
bool HasOurPosition()
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0) continue;
      if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC)==MagicNumber) return true;
   }
   return false;
}
double TickSize()
{
   double ts=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE);
   return (ts>0.0?ts:_Point);
}
double RoundPriceToTick(const double price)
{
   double ts=TickSize();
   return NormalizeDouble(MathRound(price/ts)*ts,(int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS));
}
int VolumeDigits(const double step)
{
   for(int d=0;d<=8;d++) if(MathAbs(step-NormalizeDouble(step,d))<1e-10) return d;
   return 8;
}
double CalculateRiskVolume(const ENUM_ORDER_TYPE orderType,const double entry,const double sl)
{
   double equity=AccountInfoDouble(ACCOUNT_EQUITY);
   double riskMoney=equity*RiskPercent/100.0;
   double oneLotProfit=0.0;
   if(!OrderCalcProfit(orderType,_Symbol,1.0,entry,sl,oneLotProfit))
   {
      Print("RISK BLOCK: OrderCalcProfit failed. Error=",GetLastError());
      return 0.0;
   }
   double oneLotLoss=MathAbs(oneLotProfit);
   if(oneLotLoss<=0.0)
   {
      Print("RISK BLOCK: calculated one-lot loss is zero/invalid.");
      return 0.0;
   }

   double step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   double minVol=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   double maxVol=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
   if(step<=0.0 || minVol<=0.0 || maxVol<minVol)
   {
      Print("RISK BLOCK: invalid broker volume specification. min=",minVol,
            " step=",step," max=",maxVol);
      return 0.0;
   }

   double minVolumeLoss=0.0;
   if(!OrderCalcProfit(orderType,_Symbol,minVol,entry,sl,minVolumeLoss))
   {
      Print("RISK BLOCK: minimum-volume loss calculation failed. Error=",GetLastError());
      return 0.0;
   }
   minVolumeLoss=MathAbs(minVolumeLoss);

   // Never round up to the broker minimum when doing so would exceed the risk budget.
   double rawLots=riskMoney/oneLotLoss;
   double lots=MathFloor(rawLots/step+1e-10)*step;
   lots=MathMin(lots,maxVol);
   lots=NormalizeDouble(lots,VolumeDigits(step));

   if(lots+1e-10<minVol || minVolumeLoss>riskMoney*1.001)
   {
      double requiredEquity=(minVolumeLoss/(RiskPercent/100.0));
      Print("RISK BLOCK: broker minimum volume exceeds risk budget. Equity=",
            DoubleToString(equity,2)," Budget=",DoubleToString(riskMoney,2),
            " MinLot=",DoubleToString(minVol,VolumeDigits(step)),
            " EstimatedMinLotLoss=",DoubleToString(minVolumeLoss,2),
            " RequiredEquityApprox=",DoubleToString(requiredEquity,2),
            " Entry=",DoubleToString(entry,_Digits),
            " SL=",DoubleToString(sl,_Digits),
            " ATR-distance=",DoubleToString(MathAbs(entry-sl),_Digits));
      return 0.0;
   }

   double estimated=0.0;
   if(!OrderCalcProfit(orderType,_Symbol,lots,entry,sl,estimated))
   {
      Print("RISK BLOCK: final lot-risk verification failed. Error=",GetLastError());
      return 0.0;
   }
   if(MathAbs(estimated)>riskMoney*1.001)
   {
      Print("RISK BLOCK: rounded volume exceeds budget. Lots=",lots,
            " Loss=",DoubleToString(MathAbs(estimated),2),
            " Budget=",DoubleToString(riskMoney,2));
      return 0.0;
   }
   Print("RISK OK: Lots=",DoubleToString(lots,VolumeDigits(step)),
         " EstimatedSLloss=",DoubleToString(MathAbs(estimated),2),
         " Budget=",DoubleToString(riskMoney,2));
   return lots;
}
bool CheckStopsDistance(const bool isBuy,const double entry,const double sl,const double tp)
{
   int stops=(int)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL);
   double minDistance=stops*_Point;
   if(isBuy) return (sl<entry && tp>entry && entry-sl>=minDistance && tp-entry>=minDistance);
   return (sl>entry && tp<entry && sl-entry>=minDistance && entry-tp>=minDistance);
}
string RiskKey(const ulong positionIdentifier)
{
   return AccountKey()+"RISK_"+IntegerToString((long)positionIdentifier);
}
void SaveInitialRisk(const ulong positionIdentifier,const double riskDistance)
{
   if(positionIdentifier>0 && riskDistance>0)
      GlobalVariableSet(RiskKey(positionIdentifier),riskDistance);
}
double LoadInitialRisk(const ulong positionIdentifier)
{
   string key=RiskKey(positionIdentifier);
   if(!GlobalVariableCheck(key)) return 0.0;
   return GlobalVariableGet(key);
}
void OpenTrade(const int signal,const double atr)
{
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol,tick)) { statusText="BLOCKED: no tick"; return; }
   int liveSpread=(int)MathRound((tick.ask-tick.bid)/_Point);
   if(UseSpreadFilter && liveSpread>MaxSpreadPoints)
   { statusText="BLOCKED: live spread too high"; return; }

   bool isBuy=(signal>0);
   double entry=isBuy?tick.ask:tick.bid;
   double riskDistance=atr*SL_ATR;
   double sl=RoundPriceToTick(isBuy?entry-riskDistance:entry+riskDistance);
   double tp=RoundPriceToTick(isBuy?entry+riskDistance*TP_RiskReward:entry-riskDistance*TP_RiskReward);
   if(!CheckStopsDistance(isBuy,entry,sl,tp))
   { statusText="BLOCKED: broker stop-distance rule"; return; }

   ENUM_ORDER_TYPE orderType=isBuy?ORDER_TYPE_BUY:ORDER_TYPE_SELL;
   double lots=CalculateRiskVolume(orderType,entry,sl);
   if(lots<=0.0) { statusText="BLOCKED: minimum lot exceeds risk budget (see Journal)"; return; }

   double margin=0.0;
   if(!OrderCalcMargin(orderType,_Symbol,lots,entry,margin) ||
      margin>AccountInfoDouble(ACCOUNT_MARGIN_FREE))
   { statusText="BLOCKED: insufficient free margin"; return; }

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   bool requestAccepted=isBuy?trade.Buy(lots,_Symbol,0.0,sl,tp,"MR NOBODY BUY")
                             :trade.Sell(lots,_Symbol,0.0,sl,tp,"MR NOBODY SELL");
   uint retcode=trade.ResultRetcode();
   bool executed=(requestAccepted &&
                 (retcode==TRADE_RETCODE_DONE || retcode==TRADE_RETCODE_DONE_PARTIAL ||
                  retcode==TRADE_RETCODE_PLACED));
   if(!executed)
   {
      statusText="ORDER FAILED: "+trade.ResultRetcodeDescription();
      Print(statusText," retcode=",retcode);
      return;
   }

   // Save original risk using the executed deal's position identifier.
   // This avoids selecting the wrong position on hedging accounts.
   ulong dealTicket=trade.ResultDeal();
   bool riskSaved=false;
   if(dealTicket>0 && HistoryDealSelect(dealTicket))
   {
      ulong positionIdentifier=(ulong)HistoryDealGetInteger(dealTicket,DEAL_POSITION_ID);
      if(positionIdentifier>0)
      {
         SaveInitialRisk(positionIdentifier,riskDistance);
         riskSaved=true;
      }
   }
   if(!riskSaved)
      Print("WARNING: order accepted but original risk identifier could not be saved. Deal=",
            dealTicket," Retcode=",retcode);
   statusText=isBuy?"BUY ORDER ACCEPTED":"SELL ORDER ACCEPTED";
}
void ManagePositions()
{
   double atr=0.0;
   if(!ReadValue(hATR,0,1,atr) || atr<=0.0) return;
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol,tick)) return;

   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0 || PositionGetString(POSITION_SYMBOL)!=_Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=MagicNumber) continue;

      ulong identifier=(ulong)PositionGetInteger(POSITION_IDENTIFIER);
      long type=PositionGetInteger(POSITION_TYPE);
      double openPrice=PositionGetDouble(POSITION_PRICE_OPEN);
      double oldSL=PositionGetDouble(POSITION_SL);
      double oldTP=PositionGetDouble(POSITION_TP);
      double initialRisk=LoadInitialRisk(identifier);
      if(initialRisk<=0.0)
      {
         // Safe recovery: do not guess the original risk after restart.
         statusText="WARNING: original risk record missing; management paused";
         continue;
      }

      double marketPrice=type==POSITION_TYPE_BUY?tick.bid:tick.ask;
      double profitDistance=type==POSITION_TYPE_BUY?marketPrice-openPrice:openPrice-marketPrice;
      double newSL=oldSL;

      if(UseBreakEven && profitDistance>=initialRisk*BreakEvenAtR)
      {
         double be=RoundPriceToTick(openPrice+(type==POSITION_TYPE_BUY?1.0:-1.0)*BreakEvenOffsetPoints*_Point);
         if(type==POSITION_TYPE_BUY && (oldSL==0.0 || be>newSL)) newSL=be;
         if(type==POSITION_TYPE_SELL && (oldSL==0.0 || be<newSL)) newSL=be;
      }
      if(UseTrailing && profitDistance>=initialRisk*TrailStartR)
      {
         double trail=RoundPriceToTick(type==POSITION_TYPE_BUY?
                       tick.bid-atr*TrailATR:tick.ask+atr*TrailATR);
         if(type==POSITION_TYPE_BUY && trail>newSL) newSL=trail;
         if(type==POSITION_TYPE_SELL && (newSL==0.0 || trail<newSL)) newSL=trail;
      }

      newSL=RoundPriceToTick(newSL);
      bool improves=(type==POSITION_TYPE_BUY?
                     (newSL>oldSL && newSL<tick.bid):
                     ((oldSL==0.0 || newSL<oldSL) && newSL>tick.ask));
      if(!improves || newSL<=0.0) continue;

      int stops=(int)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL);
      int freeze=(int)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_FREEZE_LEVEL);
      double minDist=MathMax(stops,freeze)*_Point;
      if(type==POSITION_TYPE_BUY && tick.bid-newSL<minDist) continue;
      if(type==POSITION_TYPE_SELL && newSL-tick.ask<minDist) continue;

      trade.SetExpertMagicNumber(MagicNumber);
      if(!trade.PositionModify(ticket,newSL,oldTP))
         Print("PositionModify request failed: ",trade.ResultRetcodeDescription());
   }
}
void UpdateStatus()
{
   Comment("MR. NOBODY AI GOLD EA SCALPING 1.20\n",
           "Scalping: ",ScalpingMode?"ON":"OFF"," | Entry: EMA",ScalpEMA,"/",FastEMA,"/",SlowEMA,"\n",
           "Symbol: ",_Symbol," | TF: ",EnumToString(EntryTF),"\n",
           "Mode: ",EnableTrading?"AUTO ENABLED":"SAFE MODE - TRADING OFF","\n",
           "Status: ",statusText,"\n",
           "Risk: ",DoubleToString(RiskPercent,2),"% | Daily limit: ",
           DoubleToString(DailyLossLimitPercent,2),"%");
}

int OnInit()
{
   if(RequireXAUUSD && !IsGoldSymbol()) return INIT_FAILED;
   if(_Period!=EntryTF || RiskPercent<=0.0 || RiskPercent>2.0 ||
      DailyLossLimitPercent<=0.0 || DailyLossLimitPercent>100.0 || SL_ATR<=0.0 || TP_RiskReward<=0.0 ||
      BreakEvenAtR<=0.0 || TrailStartR<=0.0 || TrailATR<=0.0 ||
      ScalpEMA<=0 || FastEMA<=ScalpEMA || SlowEMA<=FastEMA ||
      BuyRSIMax<=BuyRSI || SellRSIMin>=SellRSI || ADXPeriod<=1 ||
      MinADX<0.0 || MaxSignalCandleATR<=0.0)
      return INIT_PARAMETERS_INCORRECT;

   hScalp=iMA(_Symbol,EntryTF,ScalpEMA,0,MODE_EMA,PRICE_CLOSE);
   hFast=iMA(_Symbol,EntryTF,FastEMA,0,MODE_EMA,PRICE_CLOSE);
   hSlow=iMA(_Symbol,EntryTF,SlowEMA,0,MODE_EMA,PRICE_CLOSE);
   hRSI=iRSI(_Symbol,EntryTF,RSIPeriod,PRICE_CLOSE);
   hMACD=iMACD(_Symbol,EntryTF,MACDFast,MACDSlow,MACDSignal,PRICE_CLOSE);
   hATR=iATR(_Symbol,EntryTF,ATRPeriod);
   hADX=iADX(_Symbol,EntryTF,ADXPeriod);
   h15Fast=iMA(_Symbol,ConfirmTF1,TrendFastEMA,0,MODE_EMA,PRICE_CLOSE);
   h15Slow=iMA(_Symbol,ConfirmTF1,TrendSlowEMA,0,MODE_EMA,PRICE_CLOSE);
   hH1Fast=iMA(_Symbol,ConfirmTF2,TrendFastEMA,0,MODE_EMA,PRICE_CLOSE);
   hH1Slow=iMA(_Symbol,ConfirmTF2,TrendSlowEMA,0,MODE_EMA,PRICE_CLOSE);

   if(hScalp==INVALID_HANDLE || hFast==INVALID_HANDLE || hSlow==INVALID_HANDLE || hRSI==INVALID_HANDLE ||
      hMACD==INVALID_HANDLE || hATR==INVALID_HANDLE || hADX==INVALID_HANDLE || h15Fast==INVALID_HANDLE ||
      h15Slow==INVALID_HANDLE || hH1Fast==INVALID_HANDLE || hH1Slow==INVALID_HANDLE)
   {
      Print("MR NOBODY EA: indicator handle creation failed. Error=",GetLastError());
      return INIT_FAILED;
   }

   trade.SetExpertMagicNumber(MagicNumber);
   EnsureDailyBaseline();

   // Do not enter immediately on the candle that was already open at EA attachment.
   lastEntryBar=iTime(_Symbol,EntryTF,0);
   statusText=EnableTrading?"SCALPING ARMED - waiting for next M5 candle":"SAFE MODE - trading disabled";
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason)
{
   Comment("");
   if(hScalp!=INVALID_HANDLE) IndicatorRelease(hScalp);
   if(hFast!=INVALID_HANDLE) IndicatorRelease(hFast);
   if(hSlow!=INVALID_HANDLE) IndicatorRelease(hSlow);
   if(hRSI!=INVALID_HANDLE) IndicatorRelease(hRSI);
   if(hMACD!=INVALID_HANDLE) IndicatorRelease(hMACD);
   if(hATR!=INVALID_HANDLE) IndicatorRelease(hATR);
   if(hADX!=INVALID_HANDLE) IndicatorRelease(hADX);
   if(h15Fast!=INVALID_HANDLE) IndicatorRelease(h15Fast);
   if(h15Slow!=INVALID_HANDLE) IndicatorRelease(h15Slow);
   if(hH1Fast!=INVALID_HANDLE) IndicatorRelease(hH1Fast);
   if(hH1Slow!=INVALID_HANDLE) IndicatorRelease(hH1Slow);
}
void OnTick()
{
   if(RequireXAUUSD && !IsGoldSymbol())
   { statusText="BLOCKED: not XAUUSD"; UpdateStatus(); return; }

   EnsureDailyBaseline();
   ManagePositions();

   if(DailyLossLimitReached())
   { statusText="BLOCKED: daily equity loss limit reached"; UpdateStatus(); return; }

   if(!EnableTrading)
   { statusText="SAFE MODE: automatic trading disabled"; UpdateStatus(); return; }

   if(OnePositionOnly && HasOurPosition())
   { statusText="MANAGING EXISTING POSITION"; UpdateStatus(); return; }

   datetime currentBar=iTime(_Symbol,EntryTF,0);
   if(currentBar==0 || currentBar==lastEntryBar)
   { UpdateStatus(); return; }
   lastEntryBar=currentBar;

   int signal=0;
   double atr=0.0;
   string reason="";
   if(!GetSignal(signal,atr,reason))
   { statusText=reason; UpdateStatus(); return; }
   if(signal==0)
   { statusText=reason; UpdateStatus(); return; }

   statusText=reason;
   OpenTrade(signal,atr);
   UpdateStatus();
}
//+------------------------------------------------------------------+
