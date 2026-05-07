#property strict
#property version   "5.4"
#property description "PAINEL v5.4 INSTITUCIONAL LIGHT (BOLD) + TELEGRAM PREMIUM + DYNAMIC SL/TP"

#include <Trade/Trade.mqh>
CTrade trade;

//================ ENUMS =================
enum ENUM_SL_TP_METHOD
{
   METHOD_ATR = 0,        // Dinâmico por ATR (RECOMENDADO)
   METHOD_PERCENTAGE = 1, // Percentual do preço
   METHOD_FIXED = 2       // Pontos fixos (original)
};

enum ENUM_LANGUAGE
{
   PORTUGUES = 0,
   ENGLISH   = 1,
   ESPANOL   = 2
};

//================ TELEGRAM INPUTS =================
input string BotToken = "SEU_BOT_TOKEN_AQUI";
input string ChatID = "SEU_CHAT_ID_AQUI";
input int SendEveryMinutes = 20;
input bool AutoTrade = true;

//================ LOTE E GERENCIAMENTO =================
input double LotSize = 0.01;
input int StopPoints = 300;
input int TakePoints = 600;

//================ NOVO: SL/TP DINÂMICO =================
input ENUM_SL_TP_METHOD StopTPMethod = METHOD_ATR;
input int ATRPeriod = 14;
input double ATRMultiplierSL = 1.5;  // Multiplicador SL
input double ATRMultiplierTP = 3.0;  // Multiplicador TP
input double PercentualSL = 0.5;     // % para método percentual
input double PercentualTP = 1.0;     // % para método percentual

//================ TIMEFRAME E ANÁLISE =================
input ENUM_TIMEFRAMES TimeFrame = PERIOD_M15;
input int Lookback = 120;
input int SwingSize = 3;
input int ADXPeriod = 14;
input int EMAPeriod = 50;

//================ OBJETIVOS E ZONES =================
input double WeeklyGoalPercent = 30.0;
input double ZoneFactor = 0.0015;
input ENUM_LANGUAGE IdiomaPainel = PORTUGUES;

//================ TELEGRAM FILTERS =================
input int SignalCooldownMinutes = 15;

//================ VARIÁVEIS GLOBAIS =================
int hADX, hEMA, hATR;
MqlRates rates[];

double WeekStartBalance = 0.0;
int StoredWeek = -1;

string PREFIX = "PANEL_";

//================ STRUCT PARA RASTREAMENTO =================
struct PositionTrack
{
   ulong ticket;
   double entry;
   double stopLoss;
   double takeProfit;
   bool isBuy;
   datetime openTime;
};

struct MessageCache
{
   string lastMessage;
   datetime lastMessageTime;
   string lastStructure;
   string lastFlow;
   bool lastExpansao;
};

MessageCache msgCache;

//================ FUNCTIONS TELEGRAM =================

string UrlEncode(string str)
{
   uchar data[];
   StringToCharArray(str, data, 0, WHOLE_ARRAY, CP_UTF8);

   string out = "";
   for(int i = 0; i < ArraySize(data); i++)
   {
      uchar c = data[i];

      if((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))
         out += CharToString(c);
      else if(c == ' ')
         out += "%20";
      else
         out += "%" + StringFormat("%02X", c);
   }
   return out;
}

void SendTelegram(string text)
{
   if(BotToken == "SEU_BOT_TOKEN_AQUI" || ChatID == "SEU_CHAT_ID_AQUI")
   {
      Print("⚠️ AVISO: BotToken ou ChatID não configurados!");
      return;
   }

   string url = "https://api.telegram.org/bot" + BotToken + "/sendMessage";
   string body = "chat_id=" + ChatID + "&text=" + UrlEncode(text);

   uchar post[];
   StringToCharArray(body, post, 0, WHOLE_ARRAY, CP_UTF8);

   char result[];
   string headers;

   int res = WebRequest("POST", url,
      "Content-Type: application/x-www-form-urlencoded; charset=UTF-8\r\n",
      5000, post, result, headers);

   if(res == -1)
      Print("❌ Erro Telegram: ", GetLastError());
   else
      Print("✅ Mensagem enviada ao Telegram!");
}

//================ FILTERS ANTI-SPAM =================

bool ShouldSendMessage(string structure, string flow, bool expansao)
{
   // Se cache está vazio, enviar
   if(msgCache.lastMessageTime == 0)
      return true;

   // Verificar se mudou algo importante
   if(msgCache.lastStructure != structure || 
      msgCache.lastFlow != flow || 
      msgCache.lastExpansao != expansao)
      return true;

   // Verificar timeout
   if(TimeCurrent() - msgCache.lastMessageTime >= SignalCooldownMinutes * 60)
      return true;

   return false;
}

void UpdateMessageCache(string structure, string flow, bool expansao)
{
   msgCache.lastStructure = structure;
   msgCache.lastFlow = flow;
   msgCache.lastExpansao = expansao;
   msgCache.lastMessageTime = TimeCurrent();
}

//================ NOVO: SL/TP DINÂMICO =================

double GetATR()
{
   double atr[];
   ArraySetAsSeries(atr, true);
   
   if(CopyBuffer(hATR, 0, 0, 1, atr) <= 0)
      return StopPoints * _Point;
   
   return atr[0];
}

void GetAdaptiveStopAndTP(double entry, bool isBuy, double &outSL, double &outTP)
{
   if(StopTPMethod == METHOD_ATR)
   {
      double atr = GetATR();
      
      if(isBuy)
      {
         outSL = entry - (atr * ATRMultiplierSL);
         outTP = entry + (atr * ATRMultiplierTP);
      }
      else
      {
         outSL = entry + (atr * ATRMultiplierSL);
         outTP = entry - (atr * ATRMultiplierTP);
      }
   }
   else if(StopTPMethod == METHOD_PERCENTAGE)
   {
      double slPercent = entry * (PercentualSL / 100.0);
      double tpPercent = entry * (PercentualTP / 100.0);
      
      if(isBuy)
      {
         outSL = entry - slPercent;
         outTP = entry + tpPercent;
      }
      else
      {
         outSL = entry + slPercent;
         outTP = entry - tpPercent;
      }
   }
   else // METHOD_FIXED
   {
      if(isBuy)
      {
         outSL = entry - (StopPoints * _Point);
         outTP = entry + (TakePoints * _Point);
      }
      else
      {
         outSL = entry + (StopPoints * _Point);
         outTP = entry - (TakePoints * _Point);
      }
   }
   
   // Garantir mínimo de pontos
   double minDistance = 10 * _Point;
   if(MathAbs(outSL - entry) < minDistance)
   {
      if(isBuy)
         outSL = entry - (StopPoints * _Point);
      else
         outSL = entry + (StopPoints * _Point);
   }
}

//================ FUNCTIONS POSIÇÕES =================

bool HasPosition()
{
   for(int i = 0; i < PositionsTotal(); i++)
   {
      if(PositionGetSymbol(i) == _Symbol)
         return true;
   }
   return false;
}

void OpenTrade(bool buy, string reason = "EA PANEL")
{
   if(HasPosition()) 
   {
      Print("⚠️ Posição já aberta. Ignorando novo sinal.");
      return;
   }

   double price = buy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                      : SymbolInfoDouble(_Symbol, SYMBOL_BID);

   double sl, tp;
   GetAdaptiveStopAndTP(price, buy, sl, tp);

   trade.SetDeviationInPoints(20);

   if(buy)
   {
      if(trade.Buy(LotSize, _Symbol, price, sl, tp, reason))
      {
         Print("✅ COMPRA aberta - Entry: ", price, " SL: ", sl, " TP: ", tp);
         SendTradeOpenNotification(true, price, sl, tp);
      }
   }
   else
   {
      if(trade.Sell(LotSize, _Symbol, price, sl, tp, reason))
      {
         Print("✅ VENDA aberta - Entry: ", price, " SL: ", sl, " TP: ", tp);
         SendTradeOpenNotification(false, price, sl, tp);
      }
   }
}

void CloseIfOpposite(bool buySignal)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) 
         continue;

      ulong ticket = PositionGetTicket(i);
      
      if(!PositionSelectByTicket(ticket))
         continue;

      long type = PositionGetInteger(POSITION_TYPE);

      if(buySignal && type == POSITION_TYPE_SELL)
      {
         trade.PositionClose(ticket);
         Print("✅ Venda fechada por sinal de compra");
      }

      if(!buySignal && type == POSITION_TYPE_BUY)
      {
         trade.PositionClose(ticket);
         Print("✅ Compra fechada por sinal de venda");
      }
   }
}

//================ FUNCTIONS PANEL =================

datetime lastSend = 0;
datetime lastSignal = 0;

string TFNome()
{
   switch(TimeFrame)
   {
      case PERIOD_M15: return "15 Min";
      case PERIOD_M30: return "30 Min";
      case PERIOD_H1:  return "1 Hora";
      case PERIOD_H4:  return "4 Horas";
   }
   return "TF";
}

void DeletePanel()
{
   ObjectsDeleteAll(0, PREFIX);
}

void CreateLabel(string name, int x, int y, int size, color clr)
{
   string obj = PREFIX + name;

   if(ObjectFind(0, obj) < 0)
   {
      ObjectCreate(0, obj, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, obj, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, obj, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, obj, OBJPROP_YDISTANCE, y);
      ObjectSetInteger(0, obj, OBJPROP_FONTSIZE, size);
      ObjectSetInteger(0, obj, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, obj, OBJPROP_SELECTABLE, false);
   }

   string obj2 = obj + "_b";
   if(ObjectFind(0, obj2) < 0)
   {
      ObjectCreate(0, obj2, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, obj2, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, obj2, OBJPROP_XDISTANCE, x + 1);
      ObjectSetInteger(0, obj2, OBJPROP_YDISTANCE, y);
      ObjectSetInteger(0, obj2, OBJPROP_FONTSIZE, size);
      ObjectSetInteger(0, obj2, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, obj2, OBJPROP_SELECTABLE, false);
   }
}

void SetTxt(string name, string txt)
{
   ObjectSetString(0, PREFIX + name, OBJPROP_TEXT, txt);
   ObjectSetString(0, PREFIX + name + "_b", OBJPROP_TEXT, txt);
}

void CreateBox(string name, int x, int y, int w, int h, color bg, color border)
{
   string obj = PREFIX + name;
   if(ObjectFind(0, obj) >= 0) 
      return;

   ObjectCreate(0, obj, OBJ_RECTANGLE_LABEL, 0, 0, 0);
   ObjectSetInteger(0, obj, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, obj, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, obj, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, obj, OBJPROP_XSIZE, w);
   ObjectSetInteger(0, obj, OBJPROP_YSIZE, h);
   ObjectSetInteger(0, obj, OBJPROP_BGCOLOR, bg);
   ObjectSetInteger(0, obj, OBJPROP_COLOR, border);
}

//================ FUNCTIONS ANÁLISE =================

double GetBuffer(int h, int b, int s)
{
   double v[];
   ArraySetAsSeries(v, true);
   if(CopyBuffer(h, b, s, 1, v) <= 0) 
      return 0;
   return v[0];
}

bool SwingHigh(int i)
{
   for(int k = 1; k <= SwingSize; k++)
      if(rates[i - k].high >= rates[i].high || rates[i + k].high >= rates[i].high)
         return false;
   return true;
}

bool SwingLow(int i)
{
   for(int k = 1; k <= SwingSize; k++)
      if(rates[i - k].low <= rates[i].low || rates[i + k].low <= rates[i].low)
         return false;
   return true;
}

void GetStructure(double &res, double &sup, double &prevRes, double &prevSup)
{
   int fh = 0, fl = 0;

   for(int i = SwingSize; i < Lookback; i++)
   {
      if(SwingHigh(i))
      {
         if(fh == 0) res = rates[i].high;
         else if(fh == 1) prevRes = rates[i].high;
         fh++;
         if(fh >= 2) break;
      }
   }

   for(int i = Lookback - 1; i >= SwingSize; i--)
   {
      if(SwingLow(i))
      {
         if(fl == 0) sup = rates[i].low;
         else if(fl == 1) prevSup = rates[i].low;
         fl++;
         if(fl >= 2) break;
      }
   }
}

string GetState(double res, double sup, double prevRes, double prevSup)
{
   if(res > prevRes && sup > prevSup) return "ALTA";
   if(res < prevRes && sup < prevSup) return "BAIXA";
   return "LATERAL";
}

void UpdateWeekBalance()
{
   MqlDateTime tm;
   TimeToStruct(TimeCurrent(), tm);

   if(tm.day_of_week == 1 && StoredWeek != tm.day)
   {
      WeekStartBalance = AccountInfoDouble(ACCOUNT_BALANCE);
      StoredWeek = tm.day;
   }

   if(WeekStartBalance <= 0)
      WeekStartBalance = AccountInfoDouble(ACCOUNT_BALANCE);
}

//================ TELEGRAM MESSAGES =================

string BuildPanelMessage(
   double price, double res, double sup,
   string structure, string decision,
   string interp, string fibtxt,
   string reversao,
   bool expansao,
   double adx, double ema0, double ema5)
{
   string trendEmoji = (structure == "ALTA") ? "📈" : (structure == "BAIXA") ? "📉" : "➖";
   string flowEmoji = (ema0 > ema5) ? "🟢" : "🔴";
   string forceEmoji = (adx > 25) ? "🔥" : "⚖️";

   string msg;

   msg += "📊 " + _Symbol + " | " + TFNome() + "\n";
   msg += "━━━━━━━━━━━━━━━\n";

   msg += trendEmoji + " Mercado: " + structure + "\n";
   msg += flowEmoji + " Fluxo: " + (ema0 > ema5 ? "Comprador" : "Vendedor") + "\n";
   msg += forceEmoji + " Força: " + (adx > 25 ? "Forte" : "Moderada") + "\n";
   msg += "💲 Preço: " + DoubleToString(price, _Digits) + "\n";
   msg += "🚨 " + decision + "\n";

   msg += "━━━━━━━━━━━━━━━\n";

   if(expansao)
   {
      msg += "🚀 Mercado fora da estrutura anterior\n";
   }
   else
   {
      msg += "🚧 Resistência: " + DoubleToString(res, _Digits) + "\n";
      msg += "🧱 Suporte: " + DoubleToString(sup, _Digits) + "\n";
   }

   msg += "━━━━━━━━━━━━━━━\n";

   msg += "🧠 " + structure + "\n";
   msg += "📍 " + interp + "\n";
   msg += "🎯 " + fibtxt;
   msg += "\n━━━━━━━━━━━━━━━\n";
   msg += reversao;

   return msg;
}

string BuildSignalMessage(string structure,
                         double zonaMin, double zonaMax,
                         double entrada, double stop)
{
   string msg;

   msg += "🚨🚨 ALERTA DE TRADE 🚨🚨\n";
   msg += "📊 " + _Symbol + " | " + TFNome() + "\n";
   msg += "━━━━━━━━━━━━━━━\n";

   if(structure == "ALTA")
      msg += "🟢 COMPRA CONFIRMADA (PULLBACK)\n";
   else
      msg += "🔴 VENDA CONFIRMADA (PULLBACK)\n";

   msg += "━━━━━━━━━━━━━━━\n";

   msg += "📍 Zona: "
         + DoubleToString(zonaMin, _Digits) + " - "
         + DoubleToString(zonaMax, _Digits) + "\n";

   msg += "🎯 Entrada: " + DoubleToString(entrada, _Digits) + "\n";
   msg += "🛑 Stop: " + DoubleToString(stop, _Digits) + "\n";

   msg += "━━━━━━━━━━━━━━━\n";
   msg += "💱 Ativo: " + _Symbol;

   return msg;
}

void SendTradeOpenNotification(bool isBuy, double entry, double sl, double tp)
{
   double risco = MathAbs(entry - sl) / _Point;
   double lucro = MathAbs(tp - entry) / _Point;
   double rr = (lucro > 0) ? (lucro / risco) : 0;

   string operacao = isBuy ? "🟢 COMPRA" : "🔴 VENDA";

   string msg;
   msg += "🚀🚀 CONTRATO ABERTO 🚀🚀\n";
   msg += "━━━━━━━━━━━━━━━━━━━━━━━\n";
   msg += operacao + "\n";
   msg += "📊 Ativo: " + _Symbol + " | ⏱ " + TFNome() + "\n";
   msg += "🕐 " + TimeToString(TimeCurrent(), TIME_DATE | TIME_MINUTES) + "\n";
   msg += "━━━━━━━━━━━━━━━━━━━━━━━\n";
   msg += "📍 Entrada: " + DoubleToString(entry, _Digits) + "\n";
   msg += "🛑 Stop Loss: " + DoubleToString(sl, _Digits) + "\n";
   msg += "🎯 Take Profit: " + DoubleToString(tp, _Digits) + "\n";
   msg += "━━━━━━━━━━━━━━━━━━━━━━━\n";
   msg += "📦 Volume: " + DoubleToString(LotSize, 2) + " lotes\n";
   msg += "📏 Risco: " + DoubleToString(risco, 0) + " pts\n";
   msg += "💰 Lucro: " + DoubleToString(lucro, 0) + " pts\n";
   msg += "📊 Razão R:R: 1:" + DoubleToString(rr, 2) + "\n";
   msg += "━━━━━━━━━━━━━━━━━━━━━━━\n";
   msg += "💰 Saldo: " + DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2) + "\n";
   msg += "📈 Equity: " + DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2) + "\n";
   msg += "💼 Margem: " + DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN_FREE), 2) + "\n";
   msg += "✅ Executado pelo EA PAINEL v5.4 (SL/TP Dinâmico)\n";

   SendTelegram(msg);
}

void CreatePanel()
{
   int chartW = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS);
   int x = chartW - 265;

   CreateBox("MAIN", x, 20, 255, 420, clrBlack, clrDimGray);

   CreateLabel("T1", x + 12, 28, 11, clrWhite);
   CreateLabel("T2", x + 165, 28, 8, clrWhite);
   CreateLabel("H2", x + 15, 396, 8, clrOrange);

   CreateLabel("A1", x + 15, 62, 8, clrWhite);
   CreateLabel("A2", x + 15, 78, 8, clrWhite);

   CreateLabel("B1", x + 15, 116, 8, clrGold);
   CreateLabel("B2", x + 15, 132, 8, clrWhite);

   CreateLabel("C1", x + 15, 170, 8, clrLime);
   CreateLabel("C2", x + 15, 186, 8, clrWhite);
   CreateLabel("C3", x + 15, 202, 8, clrGold);
   CreateLabel("C4", x + 15, 218, 8, clrWhite);
   CreateLabel("C5", x + 15, 234, 8, clrAqua);

   CreateLabel("D1", x + 15, 256, 8, clrTomato);
   CreateLabel("D2", x + 15, 272, 8, clrLime);

   CreateLabel("E1", x + 15, 308, 8, clrLime);
   CreateLabel("F1", x + 15, 330, 7, clrWhite);
   CreateLabel("G1", x + 15, 352, 7, clrAqua);
   CreateLabel("C6", x + 15, 250, 8, clrYellow);
}

//================ INIT =================

int OnInit()
{
   hADX = iADX(_Symbol, TimeFrame, ADXPeriod);
   hEMA = iMA(_Symbol, TimeFrame, EMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hATR = iATR(_Symbol, TimeFrame, ATRPeriod);

   WeekStartBalance = AccountInfoDouble(ACCOUNT_BALANCE);

   CreatePanel();

   Print("✅ EA PAINEL v5.4 iniciado!");
   Print("   Método SL/TP: ", (StopTPMethod == METHOD_ATR ? "ATR DINÂMICO" : 
                              (StopTPMethod == METHOD_PERCENTAGE ? "PERCENTUAL" : "PONTOS FIXOS")));
   Print("   AutoTrade: ", (AutoTrade ? "ATIVADO" : "DESATIVADO"));
   Print("   Ativo: ", _Symbol);

   return INIT_SUCCEEDED;
}

//================ MAIN TICK =================

void OnTick()
{
   UpdateWeekBalance();

   ArraySetAsSeries(rates, true);
   if(CopyRates(_Symbol, TimeFrame, 0, 150, rates) <= 0) 
      return;

   double res, sup, prevRes, prevSup;
   GetStructure(res, sup, prevRes, prevSup);

   double price = rates[0].close;

   double adx = GetBuffer(hADX, 0, 0);
   double ema0 = GetBuffer(hEMA, 0, 0);
   double ema5 = GetBuffer(hEMA, 0, 5);

   string structure = GetState(res, sup, prevRes, prevSup);
   string decision = structure;
   bool expansao = false;

   //================ DETECTA EXPANSÃO =================
   if(price > res || price < sup)
      expansao = true;

   if(price > res)
   {
      decision = "ROMPIMENTO DE ALTA";
      structure = "ALTA";
   }
   else if(price < sup)
   {
      decision = "ROMPIMENTO DE BAIXA";
      structure = "BAIXA";
   }

   string reversao = "⚪ Sem sinal de reversão";

   bool topFalha = (structure == "ALTA" && price < res && adx < 25);
   bool botFalha = (structure == "BAIXA" && price > sup && adx < 25);

   if(topFalha)
   {
      reversao = "🔴 Possível REVERSÃO de ALTA → BAIXA";
   }
   else if(botFalha)
   {
      reversao = "🟢 Possível REVERSÃO de BAIXA → ALTA";
   }

   //================ DETECTA PULLBACK =================
   bool pullback = false;
   double zonaCompraMin = sup - (sup * ZoneFactor);
   double zonaCompraMax = sup + (sup * ZoneFactor);
   double zonaVendaMin = res - (res * ZoneFactor);
   double zonaVendaMax = res + (res * ZoneFactor);

   if(structure == "ALTA" && price >= zonaCompraMin && price <= zonaCompraMax)
      pullback = true;

   if(structure == "BAIXA" && price >= zonaVendaMin && price <= zonaVendaMax)
      pullback = true;

   //================ SINAIS DE TRADE =================
   
   // NOVO: Sinal Tendência + Fluxo Alinhados
   string flow = (ema0 > ema5) ? "Comprador" : "Vendedor";
   bool trendFlowMatch = false;
   
   if(structure == "ALTA" && flow == "Comprador" && adx > 20)
      trendFlowMatch = true;
   
   if(structure == "BAIXA" && flow == "Vendedor" && adx > 20)
      trendFlowMatch = true;

   // Sinal Pullback
   bool sinalBuy = (structure == "ALTA" && pullback && !expansao && adx > 20 && ema0 > ema5);
   bool sinalSell = (structure == "BAIXA" && pullback && !expansao && adx > 20 && ema0 < ema5);

   if(AutoTrade)
   {
      // BUY por Tendência + Fluxo
      if(trendFlowMatch && structure == "ALTA" && !HasPosition())
      {
         CloseIfOpposite(true);
         OpenTrade(true, "TREND+FLOW COMPRA");
      }

      // SELL por Tendência + Fluxo
      if(trendFlowMatch && structure == "BAIXA" && !HasPosition())
      {
         CloseIfOpposite(false);
         OpenTrade(false, "TREND+FLOW VENDA");
      }

      // BUY por Pullback
      if(sinalBuy && !HasPosition())
      {
         CloseIfOpposite(true);
         OpenTrade(true, "PULLBACK COMPRA");
      }

      // SELL por Pullback
      if(sinalSell && !HasPosition())
      {
         CloseIfOpposite(false);
         OpenTrade(false, "PULLBACK VENDA");
      }
   }

   //================ INTERPRETAÇÕES =================
   string interp = "";
   string fibtxt = "";

   if(structure == "ALTA" && !expansao)
   {
      interp = "🟢 zona de compra: "
               + DoubleToString(sup - (sup * ZoneFactor), _Digits)
               + " - "
               + DoubleToString(sup + (sup * ZoneFactor), _Digits);

      fibtxt = "🎯 se animar pode buscar: "
               + DoubleToString(res + (MathAbs(prevRes - prevSup) * 0.618), _Digits);
   }
   else if(structure == "BAIXA" && !expansao)
   {
      interp = "🔴 zona de venda: "
               + DoubleToString(res - (res * ZoneFactor), _Digits)
               + " - "
               + DoubleToString(res + (res * ZoneFactor), _Digits);

      fibtxt = "🎯 se apertar pode cair até: "
               + DoubleToString(sup - (MathAbs(prevRes - prevSup) * 0.618), _Digits);
   }
   else if(expansao)
   {
      interp = "🚀 mercado em expansão (fora da zona)";
      fibtxt = "⏸ aguardando nova estrutura";
   }
   else
   {
      interp = "⚪ mercado lateral, sem zona clara";
      fibtxt = "⏸ sem projeção definida";
   }

   //================ SUGESTÃO DE TRADE =================
   string sugestao = "⏳ Sem sugestão";
   double entrada = 0;
   double stop = 0;

   if(pullback && !expansao)
   {
      if(structure == "ALTA")
      {
         entrada = (zonaCompraMin + zonaCompraMax) / 2.0;
         stop = zonaCompraMin;

         sugestao =
            "🟢 Compra na zona: "
            + DoubleToString(zonaCompraMin, _Digits) + " - "
            + DoubleToString(zonaCompraMax, _Digits)
            + "\n🎯 Entrada: " + DoubleToString(entrada, _Digits)
            + "\n🛑 Stop: abaixo de " + DoubleToString(stop, _Digits);
      }
      else if(structure == "BAIXA")
      {
         entrada = (zonaVendaMin + zonaVendaMax) / 2.0;
         stop = zonaVendaMax;

         sugestao =
            "🔴 Venda na zona: "
            + DoubleToString(zonaVendaMin, _Digits) + " - "
            + DoubleToString(zonaVendaMax, _Digits)
            + "\n🎯 Entrada: " + DoubleToString(entrada, _Digits)
            + "\n🛑 Stop: acima de " + DoubleToString(stop, _Digits);
      }
   }

   //================ UPDATE PANEL =================
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);

   SetTxt("H2", reversao);
   SetTxt("T1", "📊 PAINEL v5.4");
   SetTxt("T2", "⏱ " + TFNome());

   SetTxt("A1", "💰 Saldo: " + DoubleToString(balance, 2));
   SetTxt("A2", "📈 Equity: " + DoubleToString(equity, 2));

   SetTxt("B1", "🎯 Meta: " + DoubleToString(WeekStartBalance * (1.0 + WeeklyGoalPercent / 100.0), 2));
   SetTxt("B2", "🏁 Status: OK");

   SetTxt("C1", "📊 Mercado: " + structure);
   SetTxt("C2", "🔄 Fluxo: " + (ema0 > ema5 ? "🟢 comprador" : "🔴 vendedor"));
   SetTxt("C3", "💪 Força: " + (adx > 25 ? "🔥 forte" : "⚖ moderada"));
   SetTxt("C4", "💲 Preço: " + DoubleToString(price, _Digits));
   
   if(expansao)
      SetTxt("C5", "🚨 " + decision);
   else
      SetTxt("C5", "⏳ Aguardando rompimento");

   SetTxt("D1", "🚧 Resistência: " + DoubleToString(res, _Digits));
   SetTxt("D2", "🧱 Suporte: " + DoubleToString(sup, _Digits));

   SetTxt("E1", "🧠 " + structure);
   SetTxt("F1", interp);
   SetTxt("G1", fibtxt);
   SetTxt("C6", sugestao);

   //================ ALERTA TELEGRAM (COM ANTI-SPAM) =================

   bool sinalTrade = (pullback && !expansao);

   if(sinalTrade && (TimeCurrent() - lastSignal > SignalCooldownMinutes * 60))
   {
      string msgSignal;

      if(structure == "ALTA")
      {
         msgSignal = BuildSignalMessage(structure,
                                        zonaCompraMin, zonaCompraMax,
                                        entrada, stop);
      }
      else
      {
         msgSignal = BuildSignalMessage(structure,
                                        zonaVendaMin, zonaVendaMax,
                                        entrada, stop);
      }

      SendTelegram(msgSignal);
      lastSignal = TimeCurrent();
   }

   //================ PAINEL PERIÓDICO (COM ANTI-SPAM) =================

   if(ShouldSendMessage(structure, flow, expansao) && 
      (TimeCurrent() - lastSend >= SendEveryMinutes * 60))
   {
      string msg = BuildPanelMessage(
         price, res, sup,
         structure, decision,
         interp, fibtxt,
         reversao,
         expansao,
         adx, ema0, ema5
      );

      SendTelegram(msg);
      UpdateMessageCache(structure, flow, expansao);
      lastSend = TimeCurrent();
   }
}

//================ DEINIT =================

void OnDeinit(const int reason)
{
   DeletePanel();
   Print("✅ EA PAINEL v5.4 finalizado!");
}
