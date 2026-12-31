using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.ServiceProcess;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

// Shows the state of the Discord tunnel next to the clock and moves to the next server when it stops working.
// This program is in the profile's AllowedApps, so its own requests take the same path as Discord's.
static class DiscordVpn
{
    const string Svc = "wiresock-client-service";
    const int SlowSeconds = 60, SlowPauseMinutes = 10;
    const string Version = "1.2", Releases = "https://github.com/ahmetfatihilhan/discord-vpn/releases/latest";
    const double FirstBackMinutes = 30, MaxBackMinutes = 240;
    // The installer writes this person's own values to sinir.txt: the limit, then the ping of the best server.
    static int SlowMs = 70, BestMs = 100000;
    static readonly string Dir = Application.StartupPath;
    static readonly string Ws = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"WireSock Secure Connect\sdk\wiresock-client.exe");
    static readonly AutoResetEvent Wake = new AutoResetEvent(false);
    static volatile bool quit, userAsked;
    static volatile int chosen = -1, lastMs = -1;
    static NotifyIcon icon;
    static MenuItem header, news;
    static SynchronizationContext ui;
    static Icon green, yellow, red;
    static string last;

    // Any answer counts, even an error page: then Discord itself has a problem and another server would not help.
    static bool Discord()
    {
        try
        {
            var req = (HttpWebRequest)WebRequest.Create("https://discord.com/api/v9/gateway");
            req.Timeout = req.ReadWriteTimeout = 6000;
            req.KeepAlive = false;
            req.Proxy = null;
            using (req.GetResponse()) return true;
        }
        catch (WebException e)
        {
            if (e.Response == null) return false;
            e.Response.Close();
            return true;
        }
    }

    // Round trip in ms, or -1 when the request does not come out of the VPN or Discord is blocked there.
    static int Check()
    {
        try
        {
            var req = (HttpWebRequest)WebRequest.Create("https://www.cloudflare.com/cdn-cgi/trace");
            req.Timeout = req.ReadWriteTimeout = 6000;
            req.KeepAlive = false;
            req.Proxy = null;
            using (var res = req.GetResponse())
            using (var r = new StreamReader(res.GetResponseStream()))
                if (!Regex.IsMatch(r.ReadToEnd(), "^warp=(on|plus)", RegexOptions.Multiline)) return -1;
            if (!Discord()) return -1;
            var ip = Dns.GetHostAddresses("www.cloudflare.com");
            using (var s = new Socket(ip[0].AddressFamily, SocketType.Stream, ProtocolType.Tcp))
            {
                var w = Stopwatch.StartNew();
                s.Connect(ip[0], 443);
                return (int)w.ElapsedMilliseconds;
            }
        }
        catch { return -1; }
    }

    // Ping belongs to no program, so it goes out over the normal connection.
    static bool Internet()
    {
        foreach (var host in new[] { "1.1.1.1", "8.8.8.8" })
            try { using (var p = new Ping()) if (p.Send(host, 2000).Status == IPStatus.Success) return true; }
            catch { }
        return false;
    }

    static int Run(string args)
    {
        using (var p = Process.Start(new ProcessStartInfo(Ws, args) { UseShellExecute = false, CreateNoWindow = true }))
        {
            if (!p.WaitForExit(20000)) { p.Kill(); return -1; }
            return p.ExitCode;
        }
    }

    static bool Installed()
    {
        return Array.Exists(ServiceController.GetServices(), s => s.ServiceName == Svc);
    }

    // One server per line, best first: profile, ping and city measured by the installer, separated by tabs.
    static string[][] Servers()
    {
        return Array.ConvertAll(File.ReadAllLines(Path.Combine(Dir, "profiller.txt")), l => l.Split('\t'));
    }

    static string[] Profiles()
    {
        return Array.ConvertAll(Servers(), s => s[0]);
    }

    static void FillServers(MenuItem menu)
    {
        menu.MenuItems.Clear();
        try
        {
            var all = Servers();
            int now = At(Profiles());
            for (int n = 0; n < all.Length; n++)
            {
                int i = n;
                string ping = i == now && lastMs >= 0 ? lastMs + "" : all[i].Length > 1 ? all[i][1] : "";
                string text = (i + 1) + ". " + (all[i].Length > 2 ? all[i][2] : "Sunucu") + (ping == "9999" ? " (kurulumda çalışmadı)" : ping != "" ? "   " + ping + " ms" : "");
                menu.MenuItems.Add(new MenuItem(text, delegate { chosen = i; Wake.Set(); }) { Checked = i == now, RadioCheck = true });
            }
        }
        catch (Exception e) { Log("liste: " + e.Message); }
        if (menu.MenuItems.Count == 0) menu.MenuItems.Add(new MenuItem("Liste okunamadı") { Enabled = false });
    }

    // GitHub answers this address with a redirect to the newest release, so no download and no rate limit.
    static void CheckNews()
    {
        try
        {
            var req = (HttpWebRequest)WebRequest.Create(Releases);
            req.Method = "HEAD";
            req.Timeout = 10000;
            req.AllowAutoRedirect = false;
            req.UserAgent = "discord-vpn";
            string to;
            using (var res = req.GetResponse()) to = res.Headers["Location"] ?? "";
            var m = Regex.Match(to, @"/tag/v?(\d+(\.\d+)+)$");
            if (!m.Success || new Version(m.Groups[1].Value) <= new Version(Version)) return;
            string v = m.Groups[1].Value, told = Path.Combine(Dir, "haber.txt");
            bool tell = !File.Exists(told) || File.ReadAllText(told) != v; // one balloon per version, the menu line stays
            File.WriteAllText(told, v);
            Log("yeni sürüm var: " + v);
            ui.Post(delegate
            {
                news.Text = "Yeni sürüm var: " + v + " (indirme sayfasını aç)";
                news.Visible = true;
                if (tell) icon.ShowBalloonTip(10000, "Discord VPN", "Yeni sürüm çıktı: " + v + ". İndirmek için buraya tıkla.", ToolTipIcon.Info);
            }, null);
        }
        catch (Exception e) { Log("sürüm kontrolü: " + e.Message); }
    }

    // Through Explorer the browser starts with the user's normal rights, not with this program's administrator rights.
    static void OpenReleases()
    {
        Process.Start("explorer.exe", Releases);
    }

    static string Current()
    {
        using (var k = Microsoft.Win32.Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\" + Svc))
            return k == null ? "" : Convert.ToString(k.GetValue("ImagePath"));
    }

    static void Use(string profile)
    {
        if (Installed())
        {
            using (var s = new ServiceController(Svc))
                try { s.Stop(); s.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(15)); } catch { }
            Run("uninstall");
            for (int i = 0; i < 10 && Installed(); i++) Thread.Sleep(1000);
        }
        if (Run("install -start-type 2 -config \"" + profile + "\" -log-level error") != 0) return;
        using (var s = new ServiceController(Svc)) s.Start();
    }

    static int At(string[] all)
    {
        string now = Current();
        return Array.FindIndex(all, p => now.Contains("\"" + p + "\""));
    }

    static int Try(string[] all, int i)
    {
        Show(yellow, "sunucu " + (i + 1) + " deneniyor");
        try { Use(all[i]); } catch (Exception e) { Log("sunucu " + (i + 1) + ": " + e.Message); return -1; }
        for (int t = 0; t < 3; t++)
        {
            Thread.Sleep(3000);
            int ms = Check();
            if (ms >= 0) { Log("sunucu " + (i + 1) + " bağlandı"); return ms; }
        }
        return -1;
    }

    // Tries every server once, starting after the current one. The current one comes last.
    static int Switch()
    {
        var all = Profiles();
        int at = At(all);
        for (int n = 1; n <= all.Length; n++)
        {
            int ms = Try(all, (at + n + all.Length) % all.Length);
            if (ms >= 0) return ms;
        }
        return -1;
    }

    // True while Discord records from any microphone, which it does during a voice call.
    static bool InCall()
    {
        try
        {
            IDevices devices;
            ((IDeviceEnumerator)new DeviceEnumerator()).EnumAudioEndpoints(Capture, 1, out devices);
            int count;
            devices.GetCount(out count);
            for (int d = 0; d < count; d++)
            {
                IDevice device;
                devices.Item(d, out device);
                object o;
                var iid = typeof(ISessionManager).GUID;
                device.Activate(ref iid, 23, IntPtr.Zero, out o);
                ISessions sessions;
                ((ISessionManager)o).GetSessionEnumerator(out sessions);
                int n;
                sessions.GetCount(out n);
                for (int i = 0; i < n; i++)
                {
                    object s;
                    sessions.GetSession(i, out s);
                    int state, pid;
                    ((ISession)s).GetState(out state);
                    if (state != 1) continue;
                    ((ISession)s).GetProcessId(out pid);
                    using (var p = Process.GetProcessById(pid)) if (p.ProcessName == "Discord") return true;
                }
            }
            return false;
        }
        catch { return true; } // unknown: rather stay on the slower server than cut a call
    }

    // Windows Core Audio, only the methods used above. The others keep the order of the interface.
    const int Capture = 1;
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class DeviceEnumerator { }
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDeviceEnumerator { void EnumAudioEndpoints(int flow, int states, out IDevices devices); }
    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDevices { void GetCount(out int count); void Item(int i, out IDevice device); }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDevice { void Activate(ref Guid iid, int context, IntPtr options, [MarshalAs(UnmanagedType.IUnknown)] out object o); }
    [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISessionManager { void A(); void B(); void GetSessionEnumerator(out ISessions sessions); }
    [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISessions { void GetCount(out int count); void GetSession(int i, [MarshalAs(UnmanagedType.IUnknown)] out object session); }
    [ComImport, Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISession
    {
        void GetState(out int state);
        void A(); void B(); void C(); void D(); void E(); void F(); void G(); void H(); void I(); void J();
        void GetProcessId(out int pid);
    }

    static void Log(string s)
    {
        try
        {
            var f = Path.Combine(Dir, "kayit.txt");
            if (File.Exists(f) && new FileInfo(f).Length > 50000) File.Delete(f);
            File.AppendAllText(f, DateTime.Now.ToString("dd.MM.yyyy HH:mm:ss ") + s + Environment.NewLine);
        }
        catch { }
    }

    static void Show(Icon i, string s)
    {
        string state = Regex.Replace(s, @"\d+ ms", "");
        if (state != last) { last = state; Log(s); }
        ui.Post(delegate { icon.Icon = i; icon.Text = "Discord VPN: " + s; header.Text = icon.Text; }, null);
    }

    static void Loop()
    {
        try
        {
            var v = File.ReadAllLines(Path.Combine(Dir, "sinir.txt"));
            SlowMs = int.Parse(v[0]);
            BestMs = int.Parse(v[1]);
        }
        catch { }
        int bad = 0;
        DateTime? farSince = null;
        double backMinutes = FirstBackMinutes;
        bool pinned = false; // the user chose this server, so do not leave it only for a better ping
        DateTime nextNews = DateTime.MinValue;
        DateTime? slowSince = null;
        DateTime pauseUntil = DateTime.MinValue;
        while (!quit)
        {
            int wait = 20000;
            try
            {
                int ms;
                if (userAsked) { userAsked = false; pinned = true; bad = 0; ms = Switch(); }
                else if (chosen >= 0)
                {
                    var all = Profiles();
                    int at = At(all), to = chosen;
                    chosen = -1;
                    pinned = true;
                    bad = 0;
                    ms = Try(all, to);
                    if (ms < 0 && at >= 0 && at != to) ms = Try(all, at);
                }
                else ms = Check();

                if (ms <= SlowMs) slowSince = null;
                else if (slowSince == null) slowSince = DateTime.UtcNow;
                else if ((DateTime.UtcNow - slowSince.Value).TotalSeconds >= SlowSeconds && DateTime.UtcNow >= pauseUntil)
                {
                    Log("ping " + SlowMs + " ms üstünde kaldı (" + ms + " ms)");
                    slowSince = null;
                    pinned = false;
                    ms = Switch();
                    // Still slow on the new server: the user's own connection is the slow part, so stop cutting the call.
                    pauseUntil = DateTime.UtcNow.AddMinutes(ms > SlowMs ? 60 : SlowPauseMinutes);
                }

                if (ms < 0 || ms <= BestMs + 20) farSince = null;
                else if (farSince == null) farSince = DateTime.UtcNow;
                else if (!pinned && (DateTime.UtcNow - farSince.Value).TotalMinutes >= backMinutes && !InCall())
                {
                    var all = Profiles();
                    int at = At(all);
                    farSince = null;
                    if (at > 0)
                    {
                        // Each try cuts Discord for a moment, so they get rarer until the next restart.
                        backMinutes = Math.Min(MaxBackMinutes, backMinutes * 2);
                        Log("en iyi sunucuya dönülüyor");
                        ms = Try(all, 0);
                        if (ms < 0) ms = Try(all, at);
                    }
                }

                lastMs = ms;
                if (ms >= 0 && DateTime.UtcNow >= nextNews) { nextNews = DateTime.UtcNow.AddHours(24); CheckNews(); }
                if (ms >= 0) { bad = 0; Show(green, "bağlı, " + ms + " ms"); }
                else if (!Internet()) { bad = 0; Show(red, "internet yok"); }
                else if (++bad < 3) { Show(yellow, "bağlantı kontrol ediliyor"); wait = 5000; }
                else
                {
                    bad = 0;
                    pinned = false;
                    ms = Switch();
                    if (ms >= 0) Show(green, "bağlı, " + ms + " ms");
                    else { Show(red, "bağlanamadı, tekrar denenecek"); wait = 120000; }
                }
            }
            catch (Exception e) { Log(e.Message); }
            if (!quit) Wake.WaitOne(wait);
        }
        ui.Post(delegate { Application.Exit(); }, null);
    }

    static Icon Dot(Color c)
    {
        using (var b = new Bitmap(32, 32))
        using (var g = Graphics.FromImage(b))
        using (var br = new SolidBrush(c))
        {
            g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            g.FillEllipse(br, 3, 3, 26, 26);
            return Icon.FromHandle(b.GetHicon());
        }
    }

    [STAThread]
    static int Main(string[] args)
    {
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
        if (args.Length > 0) return Check() >= 0 ? 0 : 1; // -test: used by the installer

        bool first;
        using (new Mutex(true, @"Global\DiscordVpnIzleyici", out first))
        {
            if (!first) return 0;
            green = Dot(Color.LimeGreen); yellow = Dot(Color.Gold); red = Dot(Color.Red);
            ui = new WindowsFormsSynchronizationContext();
            header = new MenuItem("Discord VPN") { Enabled = false };
            icon = new NotifyIcon { Icon = yellow, Text = "Discord VPN: kontrol ediliyor", Visible = true };
            news = new MenuItem("", delegate { OpenReleases(); }) { Visible = false };
            icon.BalloonTipClicked += delegate { OpenReleases(); };
            var servers = new MenuItem("Sunucu seç");
            servers.MenuItems.Add("-"); // filled each time the menu opens
            icon.ContextMenu = new ContextMenu(new[] {
                header,
                news,
                new MenuItem("-"),
                servers,
                new MenuItem("Yeniden bağlan (sıradaki sunucu)", delegate { userAsked = true; Wake.Set(); }),
                // The loop ends first, so the VPN is never left half switched.
                new MenuItem("Çık (VPN çalışmaya devam eder)", delegate { icon.Visible = false; quit = true; Wake.Set(); })
            });
            icon.ContextMenu.Popup += delegate { FillServers(servers); };
            new Thread(Loop).Start();
            Application.Run();
            return 0;
        }
    }
}
