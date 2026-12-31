using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.ServiceProcess;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

// Shows the state of the Discord tunnel next to the clock and moves to the next server when it stops working.
// This program is in the profile's AllowedApps, so its own requests take the same path as Discord's.
static class DiscordVpn
{
    const string Svc = "wiresock-client-service";
    static readonly string Dir = Application.StartupPath;
    static readonly string Ws = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"WireSock Secure Connect\sdk\wiresock-client.exe");
    static readonly AutoResetEvent Wake = new AutoResetEvent(false);
    static volatile bool quit, userAsked;
    static NotifyIcon icon;
    static MenuItem header;
    static SynchronizationContext ui;
    static Icon green, yellow, red;
    static string last;

    // Round trip in ms, or -1 when the request does not come out of the VPN.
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

    static string[] Profiles()
    {
        return File.ReadAllLines(Path.Combine(Dir, "profiller.txt"));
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

    // Tries every server once, starting after the current one. The current one comes last.
    static int Switch()
    {
        var all = Profiles();
        string now = Current();
        int at = Array.FindIndex(all, p => now.Contains("\"" + p + "\""));
        for (int n = 1; n <= all.Length; n++)
        {
            int i = (at + n + all.Length) % all.Length;
            Show(yellow, "sunucu " + (i + 1) + " deneniyor");
            try { Use(all[i]); } catch (Exception e) { Log("sunucu " + (i + 1) + ": " + e.Message); continue; }
            for (int t = 0; t < 3; t++)
            {
                Thread.Sleep(3000);
                int ms = Check();
                if (ms >= 0) { Log("sunucu " + (i + 1) + " bağlandı"); return ms; }
            }
        }
        return -1;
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
        int bad = 0;
        while (!quit)
        {
            int wait = 20000;
            try
            {
                int ms;
                if (userAsked) { userAsked = false; bad = 0; ms = Switch(); }
                else ms = Check();

                if (ms >= 0) { bad = 0; Show(green, "bağlı, " + ms + " ms"); }
                else if (!Internet()) { bad = 0; Show(red, "internet yok"); }
                else if (++bad < 3) { Show(yellow, "bağlantı kontrol ediliyor"); wait = 5000; }
                else
                {
                    bad = 0;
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
            icon.ContextMenu = new ContextMenu(new[] {
                header,
                new MenuItem("-"),
                new MenuItem("Yeniden bağlan (sıradaki sunucu)", delegate { userAsked = true; Wake.Set(); }),
                // The loop ends first, so the VPN is never left half switched.
                new MenuItem("Çık (VPN çalışmaya devam eder)", delegate { icon.Visible = false; quit = true; Wake.Set(); })
            });
            new Thread(Loop).Start();
            Application.Run();
            return 0;
        }
    }
}
