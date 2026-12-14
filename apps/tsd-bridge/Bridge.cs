using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace WarehouseCount {
    internal delegate string Exchange(string route, string body, string warehouse, string price);

    internal sealed class OneC : IDisposable {
        private object connector;
        private object session;
        private object dataProcessors;
        private object processorDefinition;
        private object adapter;
        private static string Quote(string s) { return "\"" + s.Replace("\"", "\"\"") + "\""; }
        internal OneC(string cluster, string database, string login, string password) {
            Diagnostics.AddSecret(password);
            Diagnostics.Write("com.connect.begin server=" + cluster + " database=" + database);
            var type = Type.GetTypeFromProgID("V83.COMConnector");
            if (type == null) throw new InvalidOperationException("Установите компонент COM-соединение платформы 8.3.22.1750 той же разрядности, что и программа обмена.");
            connector = Activator.CreateInstance(type);
            // Не оставляем завершённые подключения во внутреннем пуле
            // COMConnector. Свойства доступны не во всех сборках платформы,
            // поэтому старые/ограниченные версии просто пропускаем.
            TrySetConnectorProperty("PoolCapacity", 0);
            TrySetConnectorProperty("MaxConnections", 1);
            string options = "Srvr=" + Quote(cluster) + ";Ref=" + Quote(database) + ";";
            if (login.Length > 0) options += "Usr=" + Quote(login) + ";Pwd=" + Quote(password) + ";";
            try { session = ((dynamic)connector).Connect(options); }
            catch (Exception error) {
                string details = error.GetBaseException().Message;
                int hresult = Marshal.GetHRForException(error.GetBaseException());
                Dispose();
                throw new InvalidOperationException("1С отклонила подключение: " + details + " (HRESULT 0x" + hresult.ToString("X8") + "). Проверьте сервер, имя базы и учетные данные.", error);
            }
            try {
                // Не оставляем временные RCW от цепочки вызовов. Каждый из
                // этих объектов держит ссылку на внешнее соединение 1С.
                dataProcessors = ((dynamic)session).DataProcessors;
                processorDefinition = ((dynamic)dataProcessors).ТСД_Подключение;
                adapter = ((dynamic)processorDefinition).Create();
            }
            catch (Exception error) {
                Diagnostics.Write("com.adapter.error " + Diagnostics.Describe(error));
                Dispose(); throw new InvalidOperationException("Не удалось создать ТСД_Подключение: " + error.Message, error);
            }
            Diagnostics.Write("com.connect.ok");
        }
        internal string Call(string route, string body, string warehouse, string price) {
            string id = Guid.NewGuid().ToString("N").Substring(0, 12);
            string stage = "com.invoke";
            var timer = System.Diagnostics.Stopwatch.StartNew();
            Diagnostics.Write("request=" + id + " begin route=" + route + " warehouse=" + warehouse + " data=" + Diagnostics.RequestSummary(body));
            try {
                object result = ((dynamic)adapter).ВыполнитьЗапрос(route, body, warehouse, price);
                stage = "com.response";
                if (!(result is string)) {
                    string resultType = result == null ? "null" : result.GetType().FullName;
                    Release(result);
                    throw new InvalidDataException("1С вернула " + resultType + " вместо строки JSON.");
                }
                stage = "com.decode";
                string response = OneCProtocol.Decode((string)result);
                if (route == "scan") {
                    var scanResult = Bridge.Json().Deserialize<Dictionary<string, object>>(response);
                    object status, context;
                    scanResult.TryGetValue("status", out status);
                    scanResult.TryGetValue("executionContext", out context);
                    Diagnostics.Write("request=" + id + " scan.result status=" + Convert.ToString(status) + " executionContext=" + (context == null ? "external" : Convert.ToString(context)));
                }
                Diagnostics.Write("request=" + id + " ok route=" + route + " ms=" + timer.ElapsedMilliseconds);
                return response;
            } catch (Exception error) {
                Diagnostics.Write("request=" + id + " fail route=" + route + " stage=" + stage + " ms=" + timer.ElapsedMilliseconds + Environment.NewLine + Diagnostics.Describe(error));
                if (error is OneCModuleException) throw;
                throw new InvalidOperationException("Сбой " + stage + ", запрос " + id + ", операция " + route + ": " + error.Message + ". Подробности — кнопка «Открыть журнал» в программе обмена.", error);
            }
        }
        internal void VerifyModule() {
            try {
                string probe = Guid.NewGuid().ToString("N");
                var response = Call("diagnostics", Bridge.Json().Serialize(new { probe }), "", "");
                OneCProtocol.VerifyModule(response, probe);
                Diagnostics.Write("module.check.ok build=" + Diagnostics.ExpectedModuleBuild + " response=" + response);
            } catch (Exception error) {
                Diagnostics.Write("module.check.fail " + Diagnostics.Describe(error));
                throw new InvalidOperationException("Модуль 1С НЕ ПРОВЕРЕН. Ожидается " + Diagnostics.ExpectedModuleBuild + ". Обновите общий модуль ТСД_Обмен в расширении, примените обновление БД и откройте новый COM-сеанс (перезапустите программу обмена). Причина: " + error.Message, error);
            }
        }
        private static void Release(object value) {
            if (value == null || !Marshal.IsComObject(value)) return;
            try { Marshal.FinalReleaseComObject(value); }
            catch (Exception error) { Diagnostics.Write("com.release.error " + Diagnostics.Describe(error)); }
        }
        private void TrySetConnectorProperty(string name, int value) {
            try {
                if (name == "PoolCapacity") ((dynamic)connector).PoolCapacity = value;
                else if (name == "MaxConnections") ((dynamic)connector).MaxConnections = value;
            } catch (Exception error) {
                // В COMConnector 8.3 свойства могут быть только для чтения.
                // Это не должно мешать штатному подключению.
                Diagnostics.Write("com.pool.property-unavailable name=" + name + ": " + error.Message);
            }
        }
        public void Dispose() {
            // Освобождаем дочерние объекты раньше самого внешнего соединения.
            // Иначе rphost видит живую ссылку и сеанс COM остаётся в списке.
            var currentAdapter = adapter; adapter = null; Release(currentAdapter);
            var currentDefinition = processorDefinition; processorDefinition = null; Release(currentDefinition);
            var currentProcessors = dataProcessors; dataProcessors = null; Release(currentProcessors);
            var currentSession = session; session = null; Release(currentSession);
            var currentConnector = connector; connector = null; Release(currentConnector);
            Diagnostics.Write("com.release.completed");
        }
    }

    internal sealed class Bridge : IDisposable {
        internal static JavaScriptSerializer Json() { return new JavaScriptSerializer { MaxJsonLength = 32 * 1024 * 1024 }; }
        internal static string ConnectionPayload(string url, string login, string password) {
            return Json().Serialize(new Dictionary<string, object> {
                ["type"] = "tsd-connection", ["version"] = 1, ["url"] = url ?? "",
                ["login"] = login ?? "", ["password"] = password ?? ""
            });
        }
        internal static string Instance(string cluster, string database, string warehouse, string price, string organization) {
            using (var hash = SHA256.Create()) {
                var bytes = Encoding.UTF8.GetBytes(string.Join("\n", cluster.ToUpperInvariant(), database.ToUpperInvariant(), warehouse, price, organization));
                return BitConverter.ToString(hash.ComputeHash(bytes),0,12).Replace("-","").ToLowerInvariant();
            }
        }
        private volatile bool stopping;
        private readonly HttpListener listener = new HttpListener();
        private readonly Exchange call;
        private readonly byte[] credentials;
        private readonly string warehouse, price, organization, root;
        private readonly Action<string> log;
        private readonly HashSet<string> updates = new HashSet<string>{"save","defer","close-day","continue-day","new-cycle"};
        private readonly string expense, income, surplusPrice;
        internal Bridge(string prefix, string password, string warehouse, string price, string organization, Exchange call, Action<string> log,
                        string expense="", string income="", string surplusPrice="") {
            this.expense=expense; this.income=income; this.surplusPrice=surplusPrice;
            this.call = call; this.warehouse = warehouse; this.price = price; this.organization = organization; this.log = log;
            credentials = Encoding.UTF8.GetBytes("tsd:" + password);
            root = new Uri(prefix).AbsolutePath + "v1/";
            listener.Prefixes.Add(prefix);
        }
        internal void Start() { listener.Start(); }
        // All calls to the external connection run on the same thread that opened it.
        internal void Serve() {
            while (!stopping && listener.IsListening) {
                HttpListenerContext ctx;
                try { ctx = listener.GetContext(); }
                catch (Exception) { if (stopping || !listener.IsListening) return; throw; }
                try { Dispatch(ctx); }
                catch (Exception ex) {
                    // Для COM-вызова 1С полезное описание может находиться
                    // во внешнем исключении, а GetBaseException() оставляет
                    // только общий NullReference-текст. Сохраняем цепочку
                    // сообщений, чтобы серверный этап был виден на ТСД.
                    var messages = new List<string>();
                    for (var current = ex; current != null; current = current.InnerException)
                        if (!string.IsNullOrWhiteSpace(current.Message) && !messages.Contains(current.Message)) messages.Add(current.Message);
                    var message = string.Join(" | ", messages);
                    if (string.IsNullOrWhiteSpace(message)) message = ex.GetBaseException().Message;
                    int marker = message.IndexOf("ТСД: ",StringComparison.Ordinal);
                    int status = ex is InvalidDataException ? 400 : marker >= 0 ? 409 : 503;
                    if (marker >= 0) message = message.Substring(marker + 5).Trim();
                    Diagnostics.Write("http.error " + ctx.Request.HttpMethod + " " + ctx.Request.Url.AbsolutePath + Environment.NewLine + Diagnostics.Describe(ex));
                    int actMarker = message.IndexOf("[ACT] ", StringComparison.Ordinal);
                    bool actError = ex is OneCModuleException && actMarker >= 0 && ctx.Request.Url.AbsolutePath.EndsWith("/operations/close-day");
                    if (actError) {
                        status = 422;
                        message = "День не закрыт. " + message.Substring(actMarker + 6).Trim();
                    }
                    message = Diagnostics.Redact(message);
                    log(message);
                    try { Error(ctx,status,actError ? "ACT_FIELDS" : status == 409 ? "CONFLICT" : "REQUEST",message); }
                    catch (IOException) { }
                    catch (HttpListenerException) { }
                    catch (ObjectDisposedException) { }
                }
                finally { ctx.Response.Close(); }
            }
        }
        private bool Authorized(string header) {
            if (header == null || !header.StartsWith("Basic ",StringComparison.OrdinalIgnoreCase)) return false;
            byte[] supplied;
            try { supplied = Convert.FromBase64String(header.Substring(6)); } catch (FormatException) { return false; }
            int diff = supplied.Length ^ credentials.Length;
            for (int i=0;i<credentials.Length;i++) diff |= credentials[i] ^ (i < supplied.Length ? supplied[i] : 0);
            return diff == 0;
        }
        private void Dispatch(HttpListenerContext ctx) {
            var req = ctx.Request;
            if (!Authorized(req.Headers["Authorization"])) { Error(ctx,401,"AUTH","Проверьте логин tsd и пароль ТСД из окна программы."); return; }
            string path = req.Url.AbsolutePath;
            if (!path.StartsWith(root,StringComparison.Ordinal)) { Error(ctx,404,"ROUTE","Адрес не найден."); return; }
            string route = path.Substring(root.Length);
            var data = new Dictionary<string,object>();
            if (req.HttpMethod == "GET") {
                if (route == "info") { SendJson(ctx,"{\"protocol\":1,\"environment\":\"test\",\"adapter\":\"ut-bridge\"}"); return; }
                if (route == "catalog" || route == "deferred") {
                    int after;
                    if (!int.TryParse(req.QueryString["after"] ?? "0",out after) || after < 0) throw new InvalidDataException("Неверная позиция очереди.");
                    data["after"] = after;
                } else if (route.StartsWith("photos/",StringComparison.Ordinal)) {
                    data["id"] = ValidId(route.Substring(7));
                    var image = Json().Deserialize<Dictionary<string,string>>(call("photo",Json().Serialize(data),warehouse,price))["image"];
                    if (string.IsNullOrEmpty(image)) { Error(ctx,404,"PHOTO","Нет фото"); return; }
                    Write(ctx,200,"image/jpeg",Thumbnail(Convert.FromBase64String(image))); return;
                } else if (route.StartsWith("reports/",StringComparison.Ordinal) && route.EndsWith(".csv",StringComparison.Ordinal)) {
                    data["id"] = ValidId(route.Substring(8,route.Length-12));
                    Write(ctx,200,"text/csv; charset=utf-8",Report.Bytes(call("report",Json().Serialize(data),warehouse,price))); return;
                } else if (route != "state") { Error(ctx,404,"ROUTE","Адрес не найден."); return; }
            } else if (req.HttpMethod == "POST") {
                if (route.StartsWith("operations/",StringComparison.Ordinal) && updates.Contains(route.Substring(11))) route = route.Substring(11);
                else if (route != "open" && route != "scan") { Error(ctx,404,"ROUTE","Адрес не найден."); return; }
                if (req.ContentLength64 < 1 || req.ContentLength64 > 8192) { Error(ctx,413,"SIZE","Недопустимый размер запроса."); return; }
                using (var reader = new StreamReader(req.InputStream,new UTF8Encoding(false,true))) {
                    try { data = Json().Deserialize<Dictionary<string,object>>(reader.ReadToEnd()); }
                    catch (ArgumentException) { throw new InvalidDataException("Некорректный JSON."); }
                }
                if (data == null) throw new InvalidDataException("Нет данных операции.");
                if (updates.Contains(route)) {
                    object operation;
                    if (!data.TryGetValue("operationId",out operation)) throw new InvalidDataException("Нет идентификатора операции.");
                    ValidId(operation as string);
                }
                if (route == "close-day") {
                    data["organization"] = organization;
                    data.Remove("expense"); data.Remove("income"); data.Remove("surplusPrice");
                    if (!String.IsNullOrEmpty(expense)) data["expense"] = ValidId(expense);
                    if (!String.IsNullOrEmpty(income)) data["income"] = ValidId(income);
                    if (!String.IsNullOrEmpty(surplusPrice)) data["surplusPrice"] = ValidId(surplusPrice);
                }
            } else { Error(ctx,405,"METHOD","Метод не поддерживается."); return; }
            string response = call(route,Json().Serialize(data),warehouse,price);
            if (route == "close-day") {
                var result = Json().Deserialize<Dictionary<string,object>>(response);
                var docs = ((System.Collections.IEnumerable)result["documents"]).Cast<string>().ToArray();
                log(docs.Length == 0 ? "День завершен. Нет документов для проведения." : "День завершен. " + string.Join(", ",docs));
            }
            SendJson(ctx,response);
        }
        private static string ValidId(string id) {
            Guid value;
            if (!Guid.TryParseExact(id,"D",out value)) throw new InvalidDataException("Неверный идентификатор.");
            return value.ToString();
        }
        private static byte[] Thumbnail(byte[] data) {
            using (var input = new MemoryStream(data))
            using (var src = Image.FromStream(input,false,false)) {
                if ((long)src.Width * src.Height > 40000000) throw new InvalidDataException("Фото слишком большое.");
                double scale = Math.Min(1,480.0 / Math.Max(src.Width,src.Height));
                using (var dest = new Bitmap(Math.Max(1,(int)(src.Width*scale)),Math.Max(1,(int)(src.Height*scale))))
                using (var g = Graphics.FromImage(dest))
                using (var output = new MemoryStream()) {
                    g.Clear(Color.White); g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    g.DrawImage(src,0,0,dest.Width,dest.Height);
                    dest.Save(output,ImageFormat.Jpeg);
                    return output.ToArray();
                }
            }
        }
        private static void Error(HttpListenerContext ctx,int status,string code,string message) {
            Write(ctx,status,"application/json; charset=utf-8",Encoding.UTF8.GetBytes(Json().Serialize(new {code,message})));
        }
        private static void SendJson(HttpListenerContext ctx,string json) {
            Write(ctx,200,"application/json; charset=utf-8",Encoding.UTF8.GetBytes(json));
        }
        private static void Write(HttpListenerContext ctx,int status,string type,byte[] content) {
            ctx.Response.StatusCode=status; ctx.Response.ContentType=type;
            ctx.Response.ContentLength64=content.Length; ctx.Response.OutputStream.Write(content,0,content.Length);
        }
        public void Dispose() { stopping=true; listener.Close(); }
    }

    internal static class Report {
        private static string Cell(string value) {
            value = value ?? "";
            if (value.Length>0 && "=+-@\t\r".IndexOf(value[0])>=0) value="'"+value;
            return "\"" + value.Replace("\"","\"\"") + "\"";
        }
        private static string Number(decimal value) { return value.ToString("0.######",CultureInfo.GetCultureInfo("ru-RU")); }
        internal static byte[] Bytes(string json) {
            var report = Bridge.Json().Deserialize<Dictionary<string,object>>(json);
            var text = new StringBuilder("\uFEFFАкт расхождений;").Append(Cell((string)report["warehouse"])).Append(';').Append(Cell((string)report["dayId"])).Append("\r\n");
            text.Append("Дата;Сотрудник;Номенклатура;Характеристика;Единица;Штрихкод;Учет при подтверждении;Факт;Разница;Розничная цена;Недостача;Излишек;Примечание\r\n");
            decimal loss=0,surplus=0;
            int missing=0;
            foreach (Dictionary<string,object> row in (System.Collections.IEnumerable)report["rows"]) {
                Func<string,string> get = k => row.ContainsKey(k) ? Convert.ToString(row[k],CultureInfo.InvariantCulture) : "";
                decimal expected=decimal.Parse(get("expected"),CultureInfo.InvariantCulture), actual=decimal.Parse(get("actual"),CultureInfo.InvariantCulture);
                decimal diff=actual-expected, price;
                string note=get("reason"), minus="", plus="";
                if (diff==0 && note=="") continue;
                bool priced=decimal.TryParse(get("retailPrice"),NumberStyles.Number,CultureInfo.InvariantCulture,out price);
                if (note=="") {
                    if (priced) {
                        decimal sum=decimal.Round(diff*price,2,MidpointRounding.AwayFromZero);
                        decimal l=Math.Max(0,-sum), s=Math.Max(0,sum);
                        loss+=l; surplus+=s; minus=Number(l); plus=Number(s);
                    } else { missing++; note="Нет розничной цены. Сумма требует оценки."; }
                }
                // Пометка ручной проверки не является причиной исключения
                // строки из расчёта недостачи/излишка. Добавляем после сумм.
                if (get("verificationMethod") == "manual")
                    note = "Без штрихкода: товар подтверждён вручную" + (note == "" ? "" : ". " + note);
                text.AppendLine(string.Join(";",Cell(get("savedAt")),Cell(get("employee")),Cell(get("name")),Cell(get("characteristic")),Cell(get("unit")),Cell(get("barcode")),Number(expected),Number(actual),Number(diff),priced ? Number(price) : "",minus,plus,Cell(note)));
            }
            text.AppendLine("Недостача;"+Number(loss)).AppendLine("Излишек;"+Number(surplus)).AppendLine("Сальдо;"+Number(surplus-loss));
            if (missing>0) text.AppendLine("Строк без цены;"+missing);
            return Encoding.UTF8.GetBytes(text.ToString());
        }
    }
}
