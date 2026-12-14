using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Collections.Generic;
namespace WarehouseCount {
    internal static class ProtocolTest {
        static void Check(bool ok,string message) { if (!ok) throw new Exception(message); }
        static readonly string id=Guid.NewGuid().ToString();
        static readonly string expense=Guid.NewGuid().ToString(), income=Guid.NewGuid().ToString(), valuation=Guid.NewGuid().ToString();
        static bool legacyScanMode;
        static string backend(string route,string request,string warehouse,string price) {
            Check(warehouse=="warehouse" && price=="price","Wrong backend identifiers");
            var obj=Bridge.Json().Deserialize<Dictionary<string,object>>(request);
            switch(route) {
                case "state": return "{\"dayId\":\""+id+"\",\"warehouse\":\"Тестовый склад\"}";
                case "catalog": Check((int)obj["after"]==7,"page"); return "{\"items\":[]}";
                case "scan":
                    // Стенд воспроизводит строгую проверку развёрнутого manual-01.
                    if (legacyScanMode) Check(obj.ContainsKey("withoutBarcode") && obj["withoutBarcode"] is bool, "Некорректный способ подтверждения товара");
                    if (obj.ContainsKey("withoutBarcode") && (bool)obj["withoutBarcode"]) {
                        Check(!obj.ContainsKey("barcode"), "No fake barcode for manual count");
                        return "{\"status\":\"match\",\"verificationMethod\":\"manual\",\"barcode\":\"\",\"validationId\":\"manual-proof\",\"expected\":\"9.75\"}";
                    }
                    if ((string)obj["barcode"]=="new-code") {
                        Check(obj.ContainsKey("withoutBarcode") && !(bool)obj["withoutBarcode"], "New barcode must use ordinary scanning");
                        return (bool)obj["bindUnknown"] ? "{\"status\":\"match\",\"validationId\":\"new-proof\",\"expected\":\"7.25\"}" : "{\"status\":\"unknown\"}";
                    }
                    if ((string)obj["barcode"]=="790920151233") return OneCProtocol.Decode(Bridge.Json().Serialize(new {
                        __tsdError=true, moduleBuild=Diagnostics.ExpectedModuleBuild, requestId="server-error-42", route="scan",
                        message="ТСД: этап barcode-write/create-record-manager: Обработчик события не найден.",
                        details="ТСД_Обмен.Модуль(419): Обработчик события не найден. subscription=ЗарегистрироватьИзмененияДляАвтономногоРежимаРегистры"
                    }));
                    Check((string)obj["barcode"]=="00123","barcode"); return "{\"status\":\"match\",\"expected\":\"7.25\"}";
                case "close-day":
                    Check((string)obj["organization"]=="selected","organization spoofed");
                    if (!legacyScanMode) Check((string)obj["expense"]==expense && (string)obj["income"]==income && (string)obj["surplusPrice"]==valuation,"act settings lost or spoofed");
                    if (obj.ContainsKey("testReject")) return OneCProtocol.Decode(Bridge.Json().Serialize(new {
                        __tsdError=true, moduleBuild=Diagnostics.ExpectedModuleBuild, requestId="act-42",
                        message="ТСД: этап operation: Модуль(916): [ACT] Списание недостач. Не заполнена статья расходов.", details="act error"
                    }));
                    return "{\"documents\":[\"Пересчет 1\"],\"state\":{}}";
                case "report":
                    Check((string)obj["id"]==id,"wrong report");
                    return "{\"dayId\":\""+id+"\",\"warehouse\":\"Склад\",\"rows\":[{\"savedAt\":\"2026-12-08\",\"employee\":\"Сотрудник\",\"name\":\"Товар\",\"barcode\":\"00123\",\"expected\":\"10\",\"actual\":\"8.5\",\"retailPrice\":\"100.00\"},{\"expected\":\"2\",\"actual\":\"3\",\"retailPrice\":\"\"}]}";
                case "open": throw new Exception("ТСД: Позиция изменилась.");
                default: throw new Exception("unexpected route "+route);
            }
        }
        static string Request(string root,string path,string body,bool auth,int status) {
            var req=(HttpWebRequest)WebRequest.Create(root+path); req.Proxy=null; req.Timeout=3000;
            if(auth) req.Headers["Authorization"]="Basic "+Convert.ToBase64String(Encoding.UTF8.GetBytes("tsd:terminalpass"));
            if(body!=null) {
                req.Method="POST"; var bytes=Encoding.UTF8.GetBytes(body);
                req.ContentLength=bytes.Length;
                using(var stream=req.GetRequestStream()) stream.Write(bytes,0,bytes.Length);
            }
            HttpWebResponse resp;
            try {resp=(HttpWebResponse)req.GetResponse();} catch(WebException ex){resp=(HttpWebResponse)ex.Response;if(resp==null) throw;}
            using(resp) using(var reader=new StreamReader(resp.GetResponseStream())) {
                string text=reader.ReadToEnd(); Check((int)resp.StatusCode==status,path+": "+resp.StatusCode+" "+text);
                return text;
            }
        }
        public static void Main(string[] args) {
            if (args.Length==1 && args[0]=="--android") {
                legacyScanMode = true;
                using (var host = new Bridge("http://127.0.0.1:18876/test/","terminalpass","warehouse","price","selected",backend,Console.WriteLine)) {
                    host.Start(); host.Serve();
                }
                return;
            }
            string logs=Path.Combine(Path.GetTempPath(), "tsd-diagnostics-"+Guid.NewGuid().ToString("N"));
            Diagnostics.Start(logs);
            Diagnostics.AddSecret("test-password-do-not-log");
            Diagnostics.Write("redaction test-password-do-not-log");
            string health=Bridge.Json().Serialize(new { module="ТСД_Обмен", build=Diagnostics.ExpectedModuleBuild, probe="test-probe", readOnly=true, errorTransport="json-v1", serverContext="server", serverBuild=Diagnostics.ExpectedModuleBuild, barcodeManager="ok", manualCountSupported=true });
            OneCProtocol.VerifyModule(health,"test-probe");
            try { OneCProtocol.VerifyModule(health,"wrong-probe"); throw new Exception("wrong health probe accepted"); } catch (InvalidDataException) { }
            try { OneCProtocol.VerifyModule(health.Replace(Diagnostics.ExpectedModuleBuild,"old-build"),"test-probe"); throw new Exception("old module accepted"); } catch (InvalidDataException) { }
            try { OneCProtocol.VerifyModule(health.Replace("\"serverContext\":\"server\"", "\"serverContext\":\"external\""),"test-probe"); throw new Exception("external worker accepted"); } catch (InvalidDataException) { }
            try { OneCProtocol.VerifyModule(health.Replace("\"barcodeManager\":\"ok\"", "\"barcodeManager\":\"failed\""),"test-probe"); throw new Exception("missing barcode manager check accepted"); } catch (InvalidDataException) { }
            try { OneCProtocol.VerifyModule(health.Replace("\"manualCountSupported\":true", "\"manualCountSupported\":false"),"test-probe"); throw new Exception("missing manual capability accepted"); } catch (InvalidDataException) { }
            try { OneCProtocol.Decode("null"); throw new Exception("null accepted"); } catch (InvalidDataException) { }
            try { OneCProtocol.Decode(""); throw new Exception("empty response accepted"); } catch (InvalidDataException) { }
            var portProbe=new TcpListener(IPAddress.Loopback,0); portProbe.Start();
            int port=((IPEndPoint)portProbe.LocalEndpoint).Port; portProbe.Stop();
            string root="http://127.0.0.1:"+port+"/test/";
            using(var bridge=new Bridge(root,"terminalpass","warehouse","price","selected",backend,Console.WriteLine,expense,income,valuation)) {
                bridge.Start(); var loop=new Thread(bridge.Serve);loop.IsBackground=true;loop.Start();
                Request(root,"v1/info",null,false,401); Request(root,"v1/info",null,true,200);
                Request(root,"v1/catalog?after=7",null,true,200); Request(root,"v1/operations/save","{}",true,400);
                Check(Request(root,"v1/scan","{\"barcode\":\"00123\"}",true,200).Contains("7.25"),"live balance");
                var manual=Request(root,"v1/scan","{\"contextId\":\"fixture-context\",\"withoutBarcode\":true}",true,200);
                Check(manual.Contains("manual-proof") && manual.Contains("9.75"), "manual confirmation lost");
                var serverError=Request(root,"v1/scan","{\"barcode\":\"790920151233\"}",true,409);
                Check(serverError.Contains("server-error-42") && serverError.Contains(Diagnostics.ExpectedModuleBuild) && serverError.Contains("barcode-write/create-record-manager"), "server diagnostics lost: "+serverError);
                Request(root,"v1/open","{}",true,409);
                var rejected=Request(root,"v1/operations/close-day",Bridge.Json().Serialize(new {testReject=true,operationId=Guid.NewGuid().ToString()}),true,422);
                Check(rejected.Contains("ACT_FIELDS") && rejected.Contains("Не заполнена статья расходов") && !rejected.Contains("Модуль(916)"),"wrong act error: "+rejected);
                Request(root,"v1/operations/close-day",Bridge.Json().Serialize(new {organization="spoof", expense="spoof", income="spoof", surplusPrice="spoof",operationId=id}),true,200);
                var csv=Request(root,"v1/reports/"+id+".csv",null,true,200);
                Check(csv.Contains("Недостача;150") && csv.Contains("без цены;1") && csv.Contains("00123"),"report "+csv);
                Request(root,"v1/reports/other.csv",null,true,400); Request(root,"v1/settings",null,true,404);
                bridge.Dispose(); Check(loop.Join(2000),"shutdown");
            }
            string savedLog=File.ReadAllText(Diagnostics.FilePath);
            Check(savedLog.Contains("ТСД_Обмен.Модуль(419)") && savedLog.Contains("server-error-42"),"server error missing from log");
            Check(!savedLog.Contains("test-password-do-not-log"),"password leaked");
            Check(Diagnostics.RequestSummary("{\"password\":\"test-password-do-not-log\",\"barcode\":\"790920151233\"}").Contains("790920151233"),"barcode not logged");
            Check(!Diagnostics.RequestSummary("{\"password\":\"test-password-do-not-log\"}").Contains("password"),"request password leaked");
            var manualCsv=Encoding.UTF8.GetString(Report.Bytes(Bridge.Json().Serialize(new {
                dayId=id, warehouse="Склад", rows=new object[] {
                    new {expected="10", actual="8.5", retailPrice="100", verificationMethod="manual", barcode=""},
                    new {expected="2", actual="3.25", retailPrice="40", verificationMethod="manual", barcode=""},
                    new {expected="2", actual="0", retailPrice="", verificationMethod="manual", barcode=""},
                    new {expected="3", actual="0", retailPrice="100", verificationMethod="manual", barcode="", reason="Нужна проверка движений"}
                }
            })));
            Check(manualCsv.Contains("Недостача;150") && manualCsv.Contains("Излишек;50") && manualCsv.Contains("Сальдо;-100"), "manual rows missing from financial totals: " + manualCsv);
            Check(manualCsv.Contains("Без штрихкода") && manualCsv.Contains("Нет розничной цены") && manualCsv.Contains("Нужна проверка движений"), "manual audit or warning lost");
            Console.WriteLine("OK: authentication, routes, live scan, conflict, day close, report, shutdown; module build/probe, JSON error transport, source line, log persistence and password redaction.");
        }
    }
}
