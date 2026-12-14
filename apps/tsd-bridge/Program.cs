using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

namespace WarehouseCount {
    internal sealed class Choice {
        public string id { get; set; }
        public string name { get; set; }
        public string display;
        public override string ToString() { return display ?? name; }
    }
    internal sealed class Options {
        public Choice[] warehouses { get; set; }
        public Choice[] prices { get; set; }
        public Choice[] organizations { get; set; }
        public Choice[] expenses { get; set; }
        public Choice[] incomes { get; set; }
    }
    internal sealed class BaseEntry {
        public string Name, Cluster, Database;
        public override string ToString() { return Name; }
        public static IEnumerable<BaseEntry> Read() {
            string path=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),"1C","1CEStart","ibases.v8i");
            if (!File.Exists(path)) yield break;
            string section="";
            foreach (string line in File.ReadLines(path)) {
                if (line.StartsWith("[") && line.EndsWith("]")) section=line.Substring(1,line.Length-2);
                if (!line.StartsWith("Connect=",StringComparison.OrdinalIgnoreCase)) continue;
                var cluster=Regex.Match(line,@"\bSrvr=""([^""]+)""",RegexOptions.IgnoreCase);
                var db=Regex.Match(line,@"\bRef=""([^""]+)""",RegexOptions.IgnoreCase);
                if (cluster.Success && db.Success) yield return new BaseEntry {Name=section,Cluster=cluster.Groups[1].Value,Database=db.Groups[1].Value};
            }
        }
    }

    internal sealed class BridgeSettings {
        public string Cluster = "";
        public string Database = "";
        public string Login = "";
        public string Password = "";
        public string Token = "";
        public string Ip = "";
        public string BaseName = "";
        public string WarehouseId = "";
        public string OrganizationId = "";
        public string PriceId = "";
        public string ActScope="", Expense="", Income="", SurplusPrice="";
    }

    internal static class SettingsStore {
        private static readonly string DirectoryPath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "WarehouseCount");
        private static readonly string FilePath = Path.Combine(DirectoryPath, "settings.json");

        internal static BridgeSettings Load() {
            try {
                if (!File.Exists(FilePath)) return new BridgeSettings();
                var serializer = Bridge.Json();
                var stored = serializer.Deserialize<Dictionary<string, object>>(File.ReadAllText(FilePath, Encoding.UTF8));
                var result = new BridgeSettings {
                    Cluster = Text(stored, "cluster"), Database = Text(stored, "database"),
                    Login = Text(stored, "login"), Token = Text(stored, "token"), Ip = Text(stored, "ip"),
                    BaseName = Text(stored, "baseName"), WarehouseId = Text(stored, "warehouseId"),
                    OrganizationId = Text(stored, "organizationId"), PriceId = Text(stored, "priceId"),
                    ActScope=Text(stored,"actScope"), Expense=Text(stored,"expense"), Income=Text(stored,"income"), SurplusPrice=Text(stored,"surplusPrice")
                };
                string protectedPassword = Text(stored, "password");
                if (protectedPassword.Length > 0) {
                    try {
                        byte[] encrypted = Convert.FromBase64String(protectedPassword);
                        result.Password = Encoding.UTF8.GetString(ProtectedData.Unprotect(encrypted, null, DataProtectionScope.CurrentUser));
                    } catch (Exception) { result.Password = ""; }
                }
                return result;
            } catch (Exception) { return new BridgeSettings(); }
        }

        internal static void Save(BridgeSettings value) {
            try {
                Directory.CreateDirectory(DirectoryPath);
                string password = "";
                if (!string.IsNullOrEmpty(value.Password)) {
                    byte[] encrypted = ProtectedData.Protect(Encoding.UTF8.GetBytes(value.Password), null, DataProtectionScope.CurrentUser);
                    password = Convert.ToBase64String(encrypted);
                }
                var payload = new Dictionary<string, object> {
                    ["cluster"] = value.Cluster ?? "", ["database"] = value.Database ?? "",
                    ["login"] = value.Login ?? "", ["password"] = password, ["token"] = value.Token ?? "",
                    ["ip"] = value.Ip ?? "", ["baseName"] = value.BaseName ?? "",
                    ["warehouseId"] = value.WarehouseId ?? "", ["organizationId"] = value.OrganizationId ?? "",
                    ["priceId"] = value.PriceId ?? "", ["actScope"]=value.ActScope,
                    ["expense"]=value.Expense, ["income"]=value.Income, ["surplusPrice"]=value.SurplusPrice
                };
                File.WriteAllText(FilePath, Bridge.Json().Serialize(payload), Encoding.UTF8);
            } catch (Exception) { }
        }

        private static string Text(Dictionary<string, object> data, string key) {
            object value;
            return data != null && data.TryGetValue(key, out value) ? Convert.ToString(value) ?? "" : "";
        }
    }

    internal sealed class MainWindow : Form {
        readonly TextBox cluster=new TextBox(), database=new TextBox(), login=new TextBox(), pass=new TextBox();
        readonly TextBox token=new TextBox(), url=new TextBox(), journal=new TextBox();
        readonly ComboBox bases=ListBox(), warehouse=ListBox(), org=ListBox(), price=ListBox(), ip=ListBox();
        readonly Button read=new Button(), start=new Button(), stop=new Button();
        readonly Button qr=new Button();
        readonly Button verify=new Button(), openLog=new Button();
        readonly Label moduleStatus=new Label();
        readonly BridgeSettings settings;
        readonly ComboBox expense=ListBox(), income=ListBox(), surplusPrice=ListBox();
        bool loadingActs;
        volatile Bridge server;
        bool running;
        private static ComboBox ListBox() { return new ComboBox { DropDownStyle=ComboBoxStyle.DropDownList }; }
        public MainWindow() {
            Text="Ревизия склада · программа обмена · " + Diagnostics.Version; AutoScaleMode=AutoScaleMode.Font;
            Font=new Font("Segoe UI",10); MinimumSize=new Size(650,690); Size=new Size(740,780);
            var grid=new TableLayoutPanel { Dock=DockStyle.Fill, Padding=new Padding(16), ColumnCount=2, AutoScroll=true };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute,190)); grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
            Controls.Add(grid);
            settings = SettingsStore.Load();
            Add(grid,"База из списка 1С",bases); Add(grid,"Сервер 1С",cluster); Add(grid,"Имя тестовой базы",database);
            Add(grid,"Пользователь 1С",login); pass.UseSystemPasswordChar=true; Add(grid,"Пароль 1С",pass);
            cluster.Text=settings.Cluster; database.Text=settings.Database; login.Text=settings.Login; pass.Text=settings.Password;
            read.Text="Получить список из 1С"; read.AutoSize=true; Add(grid,"",read);
            verify.Text="Проверить модуль 1С"; verify.AutoSize=true; Add(grid,"",verify);
            moduleStatus.Text="Ещё не проверен"; moduleStatus.AutoSize=true; Add(grid,"Модуль 1С",moduleStatus);
            Add(grid,"Склад",warehouse); Add(grid,"Организация",org); Add(grid,"Розничный вид цены",price);
            Add(grid,"Расходы недостач",expense); Add(grid,"Доходы излишков",income);
            Add(grid,"Вид цены излишков",surplusPrice);
            Add(grid,"IP компьютера",ip); Add(grid,"Пароль ТСД",token);
            var buttons=new FlowLayoutPanel { AutoSize=true }; start.Text="Запустить"; stop.Text="Остановить";
            buttons.Controls.Add(start); buttons.Controls.Add(stop); Add(grid,"Обмен с ТСД",buttons);
            url.ReadOnly=true; var qrRow=new FlowLayoutPanel {AutoSize=true}; qrRow.Controls.Add(url); qrRow.Controls.Add(qr);
            Add(grid,"Подключение для ТСД",qrRow); journal.Multiline=true; journal.ReadOnly=true;
            journal.ScrollBars=ScrollBars.Vertical; journal.Height=130; Add(grid,"Сообщения",journal);
            openLog.Text="Открыть журнал"; openLog.AutoSize=true; Add(grid,"Диагностика",openLog);
            byte[] random=new byte[9]; using (var gen=RandomNumberGenerator.Create()) gen.GetBytes(random);
            token.Text=string.IsNullOrEmpty(settings.Token) ? BitConverter.ToString(random).Replace("-","").ToLowerInvariant() : settings.Token;
            foreach (var address in NetworkInterface.GetAllNetworkInterfaces().Where(n=>n.OperationalStatus==OperationalStatus.Up)
                .SelectMany(n=>n.GetIPProperties().UnicastAddresses).Select(a=>a.Address)
                .Where(a=>a.AddressFamily==AddressFamily.InterNetwork).Distinct()
                .OrderByDescending(a=>a.GetAddressBytes()[0]==100 && a.GetAddressBytes()[1]>=64 && a.GetAddressBytes()[1]<128)) ip.Items.Add(address.ToString());
            if (ip.Items.Count>0) {
                int savedIp=ip.Items.IndexOf(settings.Ip);
                ip.SelectedIndex=savedIp >= 0 ? savedIp : 0;
            }
            bases.SelectedIndexChanged+=(s,e)=>{var b=bases.SelectedItem as BaseEntry; if(b!=null){cluster.Text=b.Cluster;database.Text=b.Database;}};
            foreach (var b in BaseEntry.Read()) bases.Items.Add(b);
            if (!string.IsNullOrEmpty(settings.BaseName)) {
                for (int i=0;i<bases.Items.Count;i++) if (((BaseEntry)bases.Items[i]).Name==settings.BaseName) { bases.SelectedIndex=i; break; }
            }
            foreach (var field in new[]{cluster,database,login,pass}) field.TextChanged+=(s,e)=>{ SaveSettings(); ClearOptions(); };
            foreach (var field in new[]{token}) field.TextChanged+=(s,e)=>SaveSettings();
            foreach (var combo in new[]{warehouse,org,price,ip}) combo.SelectedIndexChanged+=(s,e)=>SaveSettings();
            bases.SelectedIndexChanged+=(s,e)=>SaveSettings();
            foreach(var combo in new[]{warehouse,org}) combo.SelectedIndexChanged+=(s,e)=>RestoreActs();
            foreach(var combo in new[]{expense,income,surplusPrice}) combo.SelectedIndexChanged+=(s,e)=>{
                if(loadingActs || ActScope()=="") return;
                settings.ActScope=ActScope(); settings.Expense=SelectedId(expense);
                settings.Income=SelectedId(income); settings.SurplusPrice=SelectedId(surplusPrice);
                SaveSettings();
            };
            read.Click+=(s,e)=>LoadOptions(); start.Click+=(s,e)=>Start(); stop.Click+=(s,e)=>{var current=server; if (current!=null) current.Dispose();};
            verify.Click+=(s,e)=>Run(c=>{});
            openLog.Click+=(s,e)=>{
                if (Diagnostics.FilePath == null) { Log("Не удалось создать журнал: " + Diagnostics.Failure); return; }
                try { Process.Start(new ProcessStartInfo(Diagnostics.FilePath) { UseShellExecute=true }); }
                catch (Exception ex) { Log("Не удалось открыть журнал: " + ex.Message + ". Файл: " + Diagnostics.FilePath); }
            };
            qr.Text="Показать QR"; qr.AutoSize=true; qr.Click+=(s,e)=>ShowQr();
            FormClosing+=(s,e)=>{var current=server; if(current!=null) current.Dispose();};
            State(false);
            Log("Выберите тестовую базу или заполните сервер и имя базы. Для входа от имени Windows оставьте пользователя пустым.");
        }
        private void Add(TableLayoutPanel grid,string caption,Control field) {
            int row=grid.RowCount++;
            grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            grid.Controls.Add(new Label {Text=caption,AutoSize=true,Anchor=AnchorStyles.Left},0,row);
            field.Dock=DockStyle.Top; field.Margin=new Padding(3,3,3,5);
            grid.Controls.Add(field,1,row);
        }
        private void Ui(Action action) { if (!IsDisposed && IsHandleCreated) { try { BeginInvoke(action); } catch (InvalidOperationException) {} } }
        private void Log(string value) {
            Diagnostics.AddSecret(pass.Text); Diagnostics.AddSecret(token.Text);
            value=Diagnostics.Redact(value);
            Diagnostics.Write("ui " + value);
            journal.AppendText(DateTime.Now.ToString("HH:mm:ss")+"  "+value+Environment.NewLine);
            if (Diagnostics.Failure != null) journal.AppendText("Журнал недоступен: " + Diagnostics.Failure + Environment.NewLine);
        }
        private void SaveSettings() {
            settings.Cluster=cluster.Text.Trim(); settings.Database=database.Text.Trim(); settings.Login=login.Text.Trim(); settings.Password=pass.Text;
            settings.Token=token.Text.Trim(); settings.Ip=ip.SelectedItem == null ? "" : ip.SelectedItem.ToString();
            settings.BaseName=bases.SelectedItem is BaseEntry ? ((BaseEntry)bases.SelectedItem).Name : settings.BaseName;
            settings.WarehouseId=warehouse.SelectedItem is Choice ? ((Choice)warehouse.SelectedItem).id : settings.WarehouseId;
            settings.OrganizationId=org.SelectedItem is Choice ? ((Choice)org.SelectedItem).id : settings.OrganizationId;
            settings.PriceId=price.SelectedItem is Choice ? ((Choice)price.SelectedItem).id : settings.PriceId;
            SettingsStore.Save(settings);
        }
        private static string SelectedId(ComboBox box) {
            var choice=box.SelectedItem as Choice; return choice==null ? "" : choice.id;
        }
        private string ActScope() {
            if(SelectedId(warehouse)=="" || SelectedId(org)=="") return "";
            return Bridge.Instance(cluster.Text.Trim(),database.Text.Trim(),SelectedId(warehouse),"acts",SelectedId(org));
        }
        private void RestoreActs() {
            if(loadingActs || expense.Items.Count==0) return;
            loadingActs=true;
            try {
                expense.SelectedIndex=income.SelectedIndex=surplusPrice.SelectedIndex=0;
                if(ActScope()!="" && settings.ActScope==ActScope()) {
                    SelectChoice(expense,settings.Expense); SelectChoice(income,settings.Income); SelectChoice(surplusPrice,settings.SurplusPrice);
                }
            } finally { loadingActs=false; }
        }
        private static void FillAct(ComboBox box, Choice[] values) {
            Fill(box,values); box.Items.Insert(0,new Choice {id="",name="По настройкам УТ"}); box.SelectedIndex=0;
        }
        private void ClearOptions() {
            loadingActs=true;
            try { foreach(var list in new[]{warehouse,org,price,expense,income,surplusPrice}) list.Items.Clear(); }
            finally { loadingActs=false; }
            start.Enabled=false; url.Clear(); moduleStatus.Text="Ещё не проверен";
        }
        private void State(bool busy) {
            running=busy;
            foreach(Control c in new Control[]{cluster,database,login,pass,bases,warehouse,org,price,expense,income,surplusPrice,ip,token,read,verify}) c.Enabled=!busy;
            start.Enabled=!busy && warehouse.Items.Count>0 && org.Items.Count>0 && price.Items.Count>0;
            qr.Enabled=!busy && !string.IsNullOrEmpty(url.Text);
            stop.Enabled=busy && server!=null;
        }
        private static void Fill(ComboBox combo, Choice[] values) {
            combo.Items.Clear();
            if(values!=null) {
                foreach(var group in values.GroupBy(v => v.name,StringComparer.CurrentCultureIgnoreCase)) {
                    foreach(var value in group) {
                        if(group.Count()>1) value.display=value.name+" ("+value.id.Substring(0,8)+")";
                        combo.Items.Add(value);
                    }
                }
            }
            if(combo.Items.Count==1) combo.SelectedIndex=0;
        }
        private static void SelectChoice(ComboBox combo, string id) {
            if (string.IsNullOrEmpty(id)) return;
            for (int i=0;i<combo.Items.Count;i++) if (((Choice)combo.Items[i]).id==id) { combo.SelectedIndex=i; return; }
        }
        private void Run(Action<OneC> action) {
            if (running) return;
            var host=cluster.Text.Trim(); var db=database.Text.Trim(); var user=login.Text.Trim(); var password=pass.Text;
            if(host.Length==0 || db.Length==0) {Log("Укажите сервер 1С и имя тестовой базы."); return;}
            State(true);
            Diagnostics.AddSecret(password); Diagnostics.AddSecret(token.Text);
            moduleStatus.Text="Проверяется…";
            var thread=new Thread(()=>{
                try {
                    using(var connection=new OneC(host,db,user,password)) {
                        connection.VerifyModule();
                        Ui(()=>{moduleStatus.Text="✓ Активен " + Diagnostics.ExpectedModuleBuild; Log("Модуль 1С подтвержден: " + Diagnostics.ExpectedModuleBuild + ". Серверное задание проверено без записи товаров.");});
                        action(connection);
                    }
                }
                catch(Exception ex) {
                    Diagnostics.Write("worker.error " + Diagnostics.Describe(ex));
                    Ui(()=>{moduleStatus.Text="Ошибка — откройте журнал"; Log(ex.Message);});
                }
                finally {
                    // Динамические вызовы COM могут оставить временные RCW
                    // до финализации. Собираем их только после окончания
                    // подключения, чтобы не замедлять каждое сканирование.
                    GC.Collect();
                    GC.WaitForPendingFinalizers();
                    GC.Collect();
                    Ui(()=>State(false));
                }
            });
            thread.IsBackground=true; thread.SetApartmentState(ApartmentState.STA); thread.Start();
        }
        private void LoadOptions() {
            ClearOptions(); Log("Подключение к 1С…");
            Run(c=>{
                var opts=Bridge.Json().Deserialize<Options>(c.Call("settings","{}","",""));
                Ui(()=>{Fill(warehouse,opts.warehouses);Fill(org,opts.organizations);Fill(price,opts.prices);
                    SelectChoice(warehouse,settings.WarehouseId); SelectChoice(org,settings.OrganizationId); SelectChoice(price,settings.PriceId);
                    loadingActs=true;
                    try { FillAct(expense,opts.expenses); FillAct(income,opts.incomes); FillAct(surplusPrice,opts.prices); }
                    finally { loadingActs=false; }
                    RestoreActs();
                    Log("Проверьте склад, организацию, статьи недостач и излишков и вид цены оприходования."); SaveSettings();});
            });
        }
        private void Start() {
            var w=warehouse.SelectedItem as Choice; var o=org.SelectedItem as Choice; var p=price.SelectedItem as Choice;
            if(w==null || o==null || p==null || ip.SelectedItem==null) {Log("Выберите склад, организацию, вид цены и IP.");return;}
            SaveSettings();
            var secret=token.Text;
            string lossId=SelectedId(expense), gainId=SelectedId(income), valuationId=SelectedId(surplusPrice);
            if(secret.Length<8 || secret.Contains(":")) {Log("Задайте пароль ТСД длиной от 8 символов без двоеточия.");return;}
            string prefix="http://"+ip.SelectedItem+":8765/"+Bridge.Instance(cluster.Text.Trim(),database.Text.Trim(),w.id,p.id,o.id)+"/";
            if(MessageBox.Show("При завершении дня программа проведет документы в базе «"+database.Text+"» по складу «"+w.name+"» и организации «"+o.name+"». Запустить обмен на тестовой копии?","Запуск ревизии",MessageBoxButtons.YesNo,MessageBoxIcon.Question)!=DialogResult.Yes) return;
            Run(c=>{
                using(var bridge=new Bridge(prefix,secret,w.id,p.id,o.id,c.Call,msg=>Ui(()=>Log(msg)),lossId,gainId,valuationId)) {
                    try { bridge.Start(); } catch(HttpListenerException ex) {
                        if(ex.ErrorCode!=5) throw;
                        Ui(()=>Reserve(prefix)); return;
                    }
                    server=bridge;
                    Ui(()=>{url.Text=prefix;stop.Enabled=true;qr.Enabled=true;Log("Ожидание ТСД. Логин терминала — tsd. Оставьте это окно открытым.");});
                    try { bridge.Serve(); } finally {server=null; Ui(()=>{url.Clear();Log("Обмен остановлен.");});}
                }
            });
        }
        private void ShowQr() {
            if (string.IsNullOrEmpty(url.Text)) { Log("Сначала запустите обмен."); return; }
            string payload=Bridge.ConnectionPayload(url.Text,"tsd",token.Text);
            using (var generator=new QRCoder.QRCodeGenerator())
            using (var data=generator.CreateQrCode(payload,QRCoder.QRCodeGenerator.ECCLevel.Q))
            {
                var code=new QRCoder.PngByteQRCode(data).GetGraphic(8);
                using (var stream=new MemoryStream(code)) using (var image=Image.FromStream(stream)) {
                    var window=new Form {Text="Подключение ТСД · QR-код", StartPosition=FormStartPosition.CenterParent, ClientSize=new Size(420,460), MinimizeBox=false, MaximizeBox=false};
                    var picture=new PictureBox {Dock=DockStyle.Fill, SizeMode=PictureBoxSizeMode.Zoom, Image=new Bitmap(image)};
                    window.Controls.Add(picture); window.ShowDialog(this); picture.Image=null; picture.Dispose();
                }
            }
        }
        private void Reserve(string prefix) {
            if(MessageBox.Show("Windows требует разрешить прослушивание адреса "+prefix+" для вашей учетной записи. Разрешить этот адрес?","Доступ к порту",MessageBoxButtons.YesNo)!=DialogResult.Yes) return;
            var sid=WindowsIdentity.GetCurrent().User.Value;
            try {
                using(var process=Process.Start(new ProcessStartInfo("netsh.exe","http add urlacl url="+prefix+" sddl=D:(A;;GX;;;"+sid+")"){UseShellExecute=true,Verb="runas"})) {
                    process.WaitForExit(); Log(process.ExitCode==0 ? "Адрес разрешен. Нажмите «Запустить»." : "Windows вернула код "+process.ExitCode+". Проверьте права на адрес.");
                }
            } catch(System.ComponentModel.Win32Exception ex){Log(ex.Message);}
        }
    }

    internal static class Program {
        [STAThread] static void Main() {
            if (Environment.Is64BitProcess && Type.GetTypeFromProgID("V83.COMConnector")==null) {
                using (var registry = Microsoft.Win32.RegistryKey.OpenBaseKey(Microsoft.Win32.RegistryHive.ClassesRoot,Microsoft.Win32.RegistryView.Registry32))
                using (var key = registry.OpenSubKey(@"V83.COMConnector\CLSID")) {
                    string alternate = Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"TsdBridge32.exe");
                    if (key!=null && File.Exists(alternate)) {
                        Process.Start(alternate);
                        return;
                    }
                }
            }
            Diagnostics.Start();
            Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainWindow());
        }
    }
}
