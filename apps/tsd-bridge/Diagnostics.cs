using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;

namespace WarehouseCount {
    internal static class Diagnostics {
        internal const string Version = "0.2.8-dev";
        internal const string ExpectedModuleBuild = "2026-12-11-manual-02";
        private static readonly object gate = new object();
        private static readonly List<string> secrets = new List<string>();
        internal static string FilePath { get; private set; }
        internal static string Failure { get; private set; }

        internal static void Start(string directory = null) {
            lock (gate) {
                try {
                    directory = directory ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "WarehouseCount", "logs");
                    Directory.CreateDirectory(directory);
                    FilePath = Path.Combine(directory, "bridge-" + DateTime.Now.ToString("yyyyMMdd-HHmmss-fff") + "-" + Process.GetCurrentProcess().Id + ".log");
                    File.WriteAllText(FilePath, "TsdBridge " + Version + "; " + (IntPtr.Size * 8) + " bit; CLR " + Environment.Version + Environment.NewLine, Encoding.UTF8);
                    Failure = null;
                } catch (Exception ex) { Failure = ex.Message; FilePath = null; }
            }
        }

        internal static void AddSecret(string secret) {
            if (string.IsNullOrEmpty(secret)) return;
            lock (gate) { if (!secrets.Contains(secret)) secrets.Add(secret); }
        }

        internal static string Redact(string text) {
            lock (gate) {
                foreach (string secret in secrets) text = (text ?? "").Replace(secret, "[скрыто]");
                return text ?? "";
            }
        }

        internal static void Write(string text) {
            lock (gate) {
                if (FilePath == null) return;
                try {
                    File.AppendAllText(FilePath, DateTimeOffset.Now.ToString("o") + " [thread " + System.Threading.Thread.CurrentThread.ManagedThreadId + "] " + Redact(text) + Environment.NewLine, Encoding.UTF8);
                } catch (Exception ex) { Failure = ex.Message; }
            }
        }

        internal static string Describe(Exception error) {
            var result = new StringBuilder();
            for (Exception current = error; current != null; current = current.InnerException)
                result.AppendLine(current.GetType().FullName + " HRESULT=0x" + current.HResult.ToString("X8") + ": " + current.Message)
                    .AppendLine(current.StackTrace);
            return Redact(result.ToString());
        }

        internal static string RequestSummary(string body) {
            // Логируем только поля операции, без строки подключения и паролей.
            try {
                var data = Bridge.Json().Deserialize<Dictionary<string, object>>(body);
                var safe = new Dictionary<string, object>();
                foreach (string key in new[] {"barcode", "bindUnknown", "withoutBarcode", "itemId", "contextId", "operationId", "dayId", "actual"}) {
                    object value;
                    if (data != null && data.TryGetValue(key, out value)) safe[key] = value;
                }
                return Redact(Bridge.Json().Serialize(safe));
            } catch (ArgumentException) { return "[невалидный JSON]"; }
        }
    }

    internal sealed class OneCModuleException : Exception {
        internal string Build { get; private set; }
        internal string RequestId { get; private set; }
        internal string Details { get; private set; }
        internal OneCModuleException(Dictionary<string, object> data)
            : base("ТСД: 1С [" + Text(data, "moduleBuild") + ", ошибка " + Text(data, "requestId") + "]: " + Text(data, "message")) {
            Build = Text(data, "moduleBuild"); RequestId = Text(data, "requestId"); Details = Text(data, "details");
        }
        private static string Text(Dictionary<string, object> data, string key) {
            object value;
            return data.TryGetValue(key, out value) ? Convert.ToString(value) : "";
        }
    }

    internal static class OneCProtocol {
        internal static string Decode(string response) {
            if (string.IsNullOrWhiteSpace(response)) throw new InvalidDataException("1С вернула пустой ответ. См. этап com.response в журнале.");
            if (response.Trim() == "null") throw new InvalidDataException("1С вернула JSON null вместо объекта.");
            Dictionary<string, object> data;
            try { data = Bridge.Json().Deserialize<Dictionary<string, object>>(response); }
            catch (ArgumentException error) { throw new InvalidDataException("1С вернула некорректный JSON.", error); }
            if (data == null) throw new InvalidDataException("1С вернула JSON null вместо объекта.");
            object marker;
            if (data.TryGetValue("__tsdError", out marker) && marker is bool && (bool)marker) {
                var error = new OneCModuleException(data);
                Diagnostics.Write("1c.error build=" + error.Build + " serverError=" + error.RequestId + Environment.NewLine + error.Details);
                throw error;
            }
            return response;
        }

        internal static void VerifyModule(string response, string probe) {
            var data = Bridge.Json().Deserialize<Dictionary<string, object>>(Decode(response));
            object build, echo, transport, module, readOnly, serverContext, serverBuild, barcodeManager, manualSupported;
            if (!data.TryGetValue("build", out build) || Convert.ToString(build) != Diagnostics.ExpectedModuleBuild
                || !data.TryGetValue("probe", out echo) || Convert.ToString(echo) != probe
                || !data.TryGetValue("errorTransport", out transport) || Convert.ToString(transport) != "json-v1"
                || !data.TryGetValue("module", out module) || Convert.ToString(module) != "ТСД_Обмен"
                || !data.TryGetValue("readOnly", out readOnly) || !(readOnly is bool) || !(bool)readOnly)
                throw new InvalidDataException("Выполняется другой модуль 1С. Ожидается " + Diagnostics.ExpectedModuleBuild + ", ответ: " + response);
            if (!data.TryGetValue("serverContext", out serverContext) || Convert.ToString(serverContext) != "server"
                || !data.TryGetValue("serverBuild", out serverBuild) || Convert.ToString(serverBuild) != Diagnostics.ExpectedModuleBuild)
                throw new InvalidDataException("Модуль 1С актуален, но серверное фоновое задание не подтвердило выполнение. Ответ: " + response);
            if (!data.TryGetValue("barcodeManager", out barcodeManager) || Convert.ToString(barcodeManager) != "ok")
                throw new InvalidDataException("Серверное задание не подтвердило создание менеджера штрихкодов без записи. Ответ: " + response);
            if (!data.TryGetValue("manualCountSupported", out manualSupported) || !(manualSupported is bool) || !(bool)manualSupported)
                throw new InvalidDataException("Модуль 1С не подтвердил поддержку пересчёта без штрихкода.");
        }
    }
}
