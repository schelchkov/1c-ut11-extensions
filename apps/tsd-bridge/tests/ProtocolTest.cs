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
        static string backend(string route,string request,string warehouse,string price) {
            Check(warehouse=="warehouse" && price=="price","Wrong backend identifiers");
            var obj=Bridge.Json().Deserialize<Dictionary<string,object>>(request);
            switch(route) {
                case "state": return "{\"dayId\":\""+id+"\",\"warehouse\":\"Тестовый склад\"}";
                case "catalog": Check((int)obj["after"]==7,"page"); return "{\"items\":[]}";
                case "scan": Check((string)obj["barcode"]=="00123","barcode"); return "{\"status\":\"match\",\"expected\":\"7.25\"}";
                case "close-day": Check((string)obj["organization"]=="selected","organization spoofed"); return "{\"documents\":[\"Пересчет 1\"],\"state\":{}}";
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
                using (var host = new Bridge("http://127.0.0.1:18876/test/","terminalpass","warehouse","price","selected",backend,Console.WriteLine)) {
                    host.Start(); host.Serve();
                }
                return;
            }
            var portProbe=new TcpListener(IPAddress.Loopback,0); portProbe.Start();
            int port=((IPEndPoint)portProbe.LocalEndpoint).Port; portProbe.Stop();
            string root="http://127.0.0.1:"+port+"/test/";
            using(var bridge=new Bridge(root,"terminalpass","warehouse","price","selected",backend,Console.WriteLine)) {
                bridge.Start(); var loop=new Thread(bridge.Serve);loop.IsBackground=true;loop.Start();
                Request(root,"v1/info",null,false,401); Request(root,"v1/info",null,true,200);
                Request(root,"v1/catalog?after=7",null,true,200); Request(root,"v1/operations/save","{}",true,400);
                Check(Request(root,"v1/scan","{\"barcode\":\"00123\"}",true,200).Contains("7.25"),"live balance");
                Request(root,"v1/open","{}",true,409);
                Request(root,"v1/operations/close-day","{\"organization\":\"spoof\",\"operationId\":\""+id+"\"}",true,200);
                var csv=Request(root,"v1/reports/"+id+".csv",null,true,200);
                Check(csv.Contains("Недостача;150") && csv.Contains("без цены;1") && csv.Contains("00123"),"report "+csv);
                Request(root,"v1/reports/other.csv",null,true,400); Request(root,"v1/settings",null,true,404);
                bridge.Dispose(); Check(loop.Join(2000),"shutdown");
            }
            Console.WriteLine("OK: authentication, HTTP routes, live scan, conflict, day close, warehouse scope, report and shutdown.");
        }
    }
}
