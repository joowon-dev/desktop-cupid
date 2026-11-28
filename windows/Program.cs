// 바탕화면 큐피트 — Windows 셸.
//
// 쪽지·친구·서버·화살·활은 전부 web\ 안의 JS 다. 이 파일은 mac/Sources/main.swift 와 같은 일을 하고,
// 다리(window.sneaky)도 같은 모양이다. 한쪽만 고치면 두 플랫폼이 다른 물건이 된다.
//
//   · 주 화면 전체를 덮는 투명 창(레이어드 + DWM 픽셀 알파 — 트리·붙여넣기 총과 같은 방식)
//   · 렌더러가 알려 준 네모(꽂힌 화살·활·카드) 위에서만 마우스를 받는다
//   · 글을 쓸 때만 키보드를 받고, 다 쓰면 쓰던 창에 포커스를 돌려준다
//   · 복구 코드(비밀 열쇠)를 자격 증명 관리자에
//
// **트리와 다른 점 — 마우스.** 트리는 창을 언제나 통과로 두고 방울 위의 클릭만 훅이 삼켰다(어느 방울인지 셸이
// 알아서). 여기는 카드에 단추와 글 칸이 있고 활을 끌어야 해서 웹뷰가 진짜 마우스를 받아야 한다. 그래서 네모 위에
// 있을 때만 **최상위 창의** WS_EX_TRANSPARENT 를 뗀다. 붙여넣기 총처럼 웹뷰의 자식 창들까지 건드리지는 않는다
// (거기서 「커서를 올리면 오버레이가 사라지는」 버그가 났다).
//
// **실제 윈도우에서 돌려 본 적이 없다.** 맥에서 컴파일만 했다.

using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using Microsoft.Win32;

namespace DesktopCupid;

static class Program
{
    [STAThread]
    static void Main()
    {
        // 둘이 뜨면 같은 화살이 두 번 꽂힌다.
        using var mutex = new Mutex(true, "DesktopCupid.SingleInstance", out var first);
        if (!first) return;

        ApplicationConfiguration.Initialize();
        Application.Run(new OverlayContext());
    }
}

/// <summary>창을 띄우지 않는 트레이 앱.</summary>
sealed class OverlayContext : ApplicationContext
{
    private readonly Overlay overlay = new();
    private readonly NotifyIcon tray = new();

    public OverlayContext()
    {
        overlay.Show();
        tray.Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath) ?? SystemIcons.Application;
        tray.Text = "바탕화면 큐피트";
        tray.Visible = true;
        Refresh();
        overlay.MenuChanged += Refresh;
    }

    private void Refresh()
    {
        var unread = overlay.Number("unread");
        tray.Text = unread > 0 ? $"바탕화면 큐피트 — 화살 {unread}개" : "바탕화면 큐피트";

        var menu = new ContextMenuStrip();
        var registered = overlay.Flag("registered");
        if (registered)
        {
            menu.Items.Add(new ToolStripMenuItem(
                $"{overlay.MenuText("name")} · {(overlay.Flag("online") ? "이어져 있어요" : "서버에 안 이어져 있어요")}") { Enabled = false });
            if (unread > 0) menu.Items.Add(new ToolStripMenuItem($"꽂혀 있는 화살 {unread}개 — 눌러서 열어요") { Enabled = false });
            menu.Items.Add(new ToolStripSeparator());
            var shoot = new ToolStripMenuItem("💘 쪽지 쏘기");
            var friends = overlay.Friends();
            if (friends.Count == 0) shoot.DropDownItems.Add(new ToolStripMenuItem("친구를 먼저 추가해요") { Enabled = false });
            foreach (var (id, name) in friends)
                shoot.DropDownItems.Add(new ToolStripMenuItem(name, null, (_, _) => overlay.Menu("shoot", id)));
            menu.Items.Add(shoot);
            menu.Items.Add(new ToolStripMenuItem("친구 · 내 코드…", null, (_, _) => overlay.Menu("friends")));
        }
        else
        {
            menu.Items.Add(new ToolStripMenuItem("시작하기…", null, (_, _) => overlay.Menu("friends")));
        }

        if (overlay.UpdateVersion is not null)
        {
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(new ToolStripMenuItem(overlay.UpdateNote ?? $"새 버전 {overlay.UpdateVersion} 설치", null,
                (_, _) => overlay.InstallUpdate()) { Enabled = !overlay.Updating });
        }
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(new ToolStripMenuItem("소리", null, (_, _) => overlay.Menu("sound")) { Checked = overlay.Flag("sound") });
        menu.Items.Add(new ToolStripMenuItem("화살 숨기기", null, (_, _) => overlay.Menu("hidden")) { Checked = overlay.Flag("hidden") });
        menu.Items.Add(new ToolStripMenuItem(registered ? "복구 코드…" : "복구 코드로 돌아가기…", null, (_, _) => overlay.Menu("recovery")));
        menu.Items.Add(new ToolStripSeparator());
        if (registered) menu.Items.Add(new ToolStripMenuItem("계정 지우기…", null, (_, _) => overlay.Menu("delete")));
        if (Overlay.Uninstaller is not null)
        {
            menu.Items.Add(new ToolStripMenuItem("바탕화면 큐피트 제거…", null, (_, _) =>
            {
                // 설치본이 만든 제거 프로그램에 넘긴다. 묻는 것도, 복구 코드를 지우는 것도 거기서 한다.
                if (!Overlay.StartUninstaller()) return;
                Quit();
            }));
        }
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(new ToolStripMenuItem($"버전 {Overlay.CurrentVersion}") { Enabled = false });
        menu.Items.Add(new ToolStripMenuItem("종료", null, (_, _) => Quit()));
        tray.ContextMenuStrip = menu;
    }

    private void Quit()
    {
        tray.Visible = false;
        overlay.Close();
        ExitThread();
    }
}

/// <summary>복구 코드를 자격 증명 관리자에 둔다. 파일에 두면 아무 프로그램이나 읽는다.</summary>
static class Vault
{
    private const string Target = "dev.joowonkoh.desktop-cupid";
    private const int CRED_TYPE_GENERIC = 1, CRED_PERSIST_LOCAL_MACHINE = 2;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct CREDENTIAL
    {
        public int Flags, Type;
        public string TargetName, Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public int CredentialBlobSize;
        public IntPtr CredentialBlob;
        public int Persist, AttributeCount;
        public IntPtr Attributes;
        public string TargetAlias, UserName;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredRead(string target, int type, int flags, out IntPtr credential);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredWrite(ref CREDENTIAL credential, int flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredDelete(string target, int type, int flags);
    [DllImport("advapi32.dll")]
    private static extern void CredFree(IntPtr buffer);

    public static string? Read()
    {
        if (!CredRead(Target, CRED_TYPE_GENERIC, 0, out var pointer)) return null;
        try
        {
            var cred = Marshal.PtrToStructure<CREDENTIAL>(pointer);
            return cred.CredentialBlobSize == 0 ? null : Marshal.PtrToStringUni(cred.CredentialBlob, cred.CredentialBlobSize / 2);
        }
        finally
        {
            CredFree(pointer);
        }
    }

    public static void Write(string? value)
    {
        if (value is null)
        {
            CredDelete(Target, CRED_TYPE_GENERIC, 0);
            return;
        }
        var bytes = Encoding.Unicode.GetBytes(value);
        var blob = Marshal.AllocHGlobal(bytes.Length);
        try
        {
            Marshal.Copy(bytes, 0, blob, bytes.Length);
            var cred = new CREDENTIAL
            {
                Type = CRED_TYPE_GENERIC, TargetName = Target, UserName = "secret", Comment = "바탕화면 큐피트 복구 코드",
                CredentialBlobSize = bytes.Length, CredentialBlob = blob, Persist = CRED_PERSIST_LOCAL_MACHINE,
            };
            CredWrite(ref cred, 0);
        }
        finally
        {
            Marshal.FreeHGlobal(blob);
        }
    }
}

sealed class Overlay : Form
{
    private const int GWL_EXSTYLE = -20;
    private const int WS_EX_TRANSPARENT = 0x00000020;
    private const int WS_EX_TOOLWINDOW = 0x00000080;
    private const int WS_EX_NOACTIVATE = 0x08000000;
    private const int WS_EX_LAYERED = 0x00080000;
    private const uint LWA_COLORKEY = 0x00000001;
    private const uint LWA_ALPHA = 0x00000002;

    [DllImport("user32.dll")] private static extern bool SetLayeredWindowAttributes(IntPtr hWnd, uint key, byte alpha, uint flags);
    [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int index);
    [DllImport("user32.dll")] private static extern int SetWindowLong(IntPtr hWnd, int index, int value);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateRectRgn(int l, int t, int r, int b);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr hObject);
    [DllImport("dwmapi.dll")] private static extern int DwmEnableBlurBehindWindow(IntPtr hWnd, ref DWM_BLURBEHIND bb);

    [StructLayout(LayoutKind.Sequential)]
    private struct DWM_BLURBEHIND
    {
        public int dwFlags;
        public bool fEnable;
        public IntPtr hRgnBlur;
        public bool fTransitionOnMaximized;
    }

    private const int DWM_BB_ENABLE = 0x1;
    private const int DWM_BB_BLURREGION = 0x2;
    private const int VK_LBUTTON = 0x01;

    private static readonly string DataDir = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "DesktopCupid");
    private static readonly string StatePath = Path.Combine(DataDir, "state.json");
    private static readonly bool Debugging = Environment.GetEnvironmentVariable("CUPID_DEBUG") is not null;

    private static void DebugLog(string text)
    {
        if (!Debugging) return;
        try
        {
            Directory.CreateDirectory(DataDir);
            File.AppendAllText(Path.Combine(DataDir, "debug.log"), $"[cupid] {DateTime.Now:HH:mm:ss.fff} {text}{Environment.NewLine}");
        }
        catch
        {
            // 로그 쓰기 실패로 앱이 죽으면 안 된다.
        }
    }

    /// <summary>값을 JS 리터럴로 만든다. 손으로 따옴표를 붙이지 않는다.</summary>
    private static string Js(object? value) => JsonSerializer.Serialize(value);

    private readonly WebView2 web = new();
    private readonly System.Windows.Forms.Timer pointerTimer = new() { Interval = 33 };
    private bool ready;

    /// <summary>렌더러가 알려 준 메뉴의 재료.</summary>
    private Dictionary<string, JsonElement> menuState = [];
    public event Action? MenuChanged;

    /// <summary>마우스를 받을 네모들. **창의 왼쪽 위에서 잰 실제 픽셀**이다.</summary>
    private List<RectangleF> hits = [];
    private bool capturing;
    private bool accepting;
    private IntPtr previousWindow;
    private bool keyboard;

    public Overlay()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        Bounds = Screen.PrimaryScreen!.Bounds;
        // DWM 합성에 맡길 때는 폼이 스스로 배경을 칠하면 안 된다. 검정은 「아무것도 없음」이다.
        BackColor = Color.Black;

        web.Dock = DockStyle.Fill;
        web.DefaultBackgroundColor = Color.Transparent;
        Controls.Add(web);

        pointerTimer.Tick += (_, _) => CheckPointer();
        SystemEvents.DisplaySettingsChanged += OnDisplaySettingsChanged;
        // 잠자기에서 깨면 실시간 연결이 끊겨 있을 수 있다.
        SystemEvents.PowerModeChanged += OnPowerModeChanged;

        var firstCheck = new System.Windows.Forms.Timer { Interval = 20_000 };
        firstCheck.Tick += (_, _) => { firstCheck.Stop(); _ = CheckForUpdateAsync(); };
        firstCheck.Start();
        updateTimer.Tick += (_, _) => _ = CheckForUpdateAsync();
        updateTimer.Start();
        var placeTimer = new System.Windows.Forms.Timer { Interval = 5000 };
        placeTimer.Tick += (_, _) => Place();
        placeTimer.Start();

        _ = InitWebAsync();
    }

    private void OnDisplaySettingsChanged(object? sender, EventArgs e) => BeginInvoke(Place);

    private void OnPowerModeChanged(object? sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode == PowerModes.Resume) BeginInvoke(() => Menu("refresh"));
    }

    // MARK: 메뉴의 재료

    public bool Flag(string key) => menuState.TryGetValue(key, out var v) && v.ValueKind == JsonValueKind.True;
    public string MenuText(string key) => menuState.TryGetValue(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";
    public int Number(string key) => menuState.TryGetValue(key, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetInt32() : 0;

    public List<(string Id, string Name)> Friends()
    {
        var list = new List<(string, string)>();
        if (!menuState.TryGetValue("friends", out var friends) || friends.ValueKind != JsonValueKind.Array) return list;
        foreach (var f in friends.EnumerateArray())
            list.Add((Str(f, "id") ?? "", Str(f, "name") ?? "?"));
        return list;
    }

    public void Menu(string action, string? arg = null)
    {
        if (arg is null) Call("__cupidMenu", action);
        else Call("__cupidMenu", action, arg);
    }

    // MARK: 자리

    private string lastRoom = "";

    private void Place()
    {
        var screen = Screen.PrimaryScreen!;
        if (Bounds != screen.Bounds) Bounds = screen.Bounds;
        // 작업 표시줄을 뺀 자리를 CSS 픽셀로.
        var dpi = DeviceDpi / 96.0;
        var inner = screen.WorkingArea;
        var room = new Dictionary<string, double>
        {
            ["x"] = (inner.Left - Bounds.Left) / dpi, ["y"] = (inner.Top - Bounds.Top) / dpi,
            ["w"] = inner.Width / dpi, ["h"] = inner.Height / dpi,
        };
        var text = Js(room);
        if (text == lastRoom) return;
        lastRoom = text;
        Call("__cupidRoom", room);
        DebugLog($"자리 {text}");
    }

    protected override void OnDpiChanged(DpiChangedEventArgs e)
    {
        base.OnDpiChanged(e);
        lastRoom = "";
        BeginInvoke(Place);
    }

    // MARK: 투명과 클릭 통과

    protected override CreateParams CreateParams
    {
        get
        {
            var p = base.CreateParams;
            // WS_EX_TRANSPARENT 는 WS_EX_LAYERED 와 같이 있어야만 클릭을 통과시킨다.
            p.ExStyle |= WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
            return p;
        }
    }

    protected override bool ShowWithoutActivation => true;

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        SetLayeredWindowAttributes(Handle, 0, 255, LWA_COLORKEY | LWA_ALPHA);
        var region = CreateRectRgn(0, 0, -1, -1);
        try
        {
            var bb = new DWM_BLURBEHIND { dwFlags = DWM_BB_ENABLE | DWM_BB_BLURREGION, fEnable = true, hRgnBlur = region };
            DebugLog($"DwmEnableBlurBehindWindow hr={DwmEnableBlurBehindWindow(Handle, ref bb)}");
        }
        finally
        {
            DeleteObject(region);
        }
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        SystemEvents.DisplaySettingsChanged -= OnDisplaySettingsChanged;
        SystemEvents.PowerModeChanged -= OnPowerModeChanged;
        base.OnFormClosed(e);
    }

    /// <summary>최상위 창의 확장 스타일 하나를 켜고 끈다. 웹뷰의 자식 창들은 건드리지 않는다.</summary>
    private void SetExStyle(int flag, bool on)
    {
        var style = GetWindowLong(Handle, GWL_EXSTYLE);
        var next = on ? style | flag : style & ~flag;
        if (next != style) SetWindowLong(Handle, GWL_EXSTYLE, next);
    }

    // MARK: 마우스

    private void CheckPointer()
    {
        var at = Cursor.Position;
        var over = Bounds.Contains(at) && hits.Any(r => r.Contains(at.X - Bounds.Left, at.Y - Bounds.Top));
        // 단추를 누른 채로 받고 있었으면 놓을 때까지 계속 받는다 — 도중에 끊으면 드래그가 밑의 창으로 샌다.
        var holding = accepting && (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;
        var accept = capturing || over || holding || keyboard;
        if (accept == accepting) return;
        accepting = accept;
        SetExStyle(WS_EX_TRANSPARENT, !accept);
        DebugLog($"마우스 {(accept ? "받음" : "통과")}");
    }

    // MARK: 키보드

    private void SetKeyboard(bool on)
    {
        keyboard = on;
        if (on)
        {
            var front = GetForegroundWindow();
            if (front != Handle) previousWindow = front;
            SetExStyle(WS_EX_NOACTIVATE, false);
            SetExStyle(WS_EX_TRANSPARENT, false);
            accepting = true;
            Activate();
            SetForegroundWindow(Handle);
            web.Focus();
        }
        else
        {
            SetExStyle(WS_EX_NOACTIVATE, true);
            if (previousWindow != IntPtr.Zero) SetForegroundWindow(previousWindow);
            previousWindow = IntPtr.Zero;
            CheckPointer();
        }
        DebugLog($"키보드 {on}");
    }

    // MARK: 업데이트와 제거 (바탕화면 트리와 같다)

    private const string ReleaseApi = "https://api.github.com/repos/joowon-dev/desktop-cupid/releases/latest";
    private const string ReleasePage = "https://joowonkoh.com/playground/desktop-cupid";
    private const string WinAssetSuffix = "-win-Setup.exe";

    private static readonly HttpClient http = new() { Timeout = TimeSpan.FromSeconds(60) };
    private readonly System.Windows.Forms.Timer updateTimer = new() { Interval = 24 * 60 * 60 * 1000 };

    public string? UpdateVersion { get; private set; }
    public string? UpdateNote { get; private set; }
    public bool Updating { get; private set; }
    private string? updateAsset;

    public static string CurrentVersion =>
        System.Reflection.Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "0.0.0";

    public static bool IsNewerVersion(string candidate, string current)
    {
        static int[] Parts(string text) => text.TrimStart('v', 'V', ' ')
            .Split('.')
            .Select(p => int.TryParse(new string(p.TakeWhile(char.IsDigit).ToArray()), out var n) ? n : 0)
            .ToArray();
        var a = Parts(candidate);
        var b = Parts(current);
        for (var i = 0; i < Math.Max(a.Length, b.Length); i += 1)
        {
            var x = i < a.Length ? a[i] : 0;
            var y = i < b.Length ? b[i] : 0;
            if (x != y) return x > y;
        }
        return false;
    }

    private async Task CheckForUpdateAsync()
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, ReleaseApi);
            request.Headers.Add("Accept", "application/vnd.github+json");
            request.Headers.Add("User-Agent", "DesktopCupid");
            using var response = await http.SendAsync(request);
            if (!response.IsSuccessStatusCode) return;
            var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync()).RootElement;
            var tag = json.GetProperty("tag_name").GetString();
            if (tag is null || !IsNewerVersion(tag, CurrentVersion)) return;
            string? asset = null;
            if (json.TryGetProperty("assets", out var assets))
            {
                foreach (var a in assets.EnumerateArray())
                {
                    var name = a.TryGetProperty("name", out var n) ? n.GetString() : null;
                    if (name is not null && name.EndsWith(WinAssetSuffix, StringComparison.OrdinalIgnoreCase))
                    {
                        asset = a.GetProperty("browser_download_url").GetString();
                        break;
                    }
                }
            }
            BeginInvoke(() =>
            {
                UpdateVersion = tag;
                updateAsset = asset;
                MenuChanged?.Invoke();
            });
        }
        catch
        {
            // 조용히.
        }
    }

    public async void InstallUpdate()
    {
        if (Updating) return;
        if (updateAsset is null)
        {
            OpenReleasePage();
            return;
        }
        Updating = true;
        UpdateNote = "내려받는 중…";
        MenuChanged?.Invoke();
        var path = Path.Combine(Path.GetTempPath(), $"DesktopCupid-{Guid.NewGuid():N}.exe");
        try
        {
            using (var request = new HttpRequestMessage(HttpMethod.Get, updateAsset))
            {
                request.Headers.Add("User-Agent", "DesktopCupid");
                using var response = await http.SendAsync(request);
                response.EnsureSuccessStatusCode();
                await using var file = File.Create(path);
                await response.Content.CopyToAsync(file);
            }
            UpdateNote = "설치하는 중…";
            MenuChanged?.Invoke();
            Process.Start(new ProcessStartInfo(path) { Arguments = "/SILENT /NORESTART", UseShellExecute = true });
            Application.Exit();
        }
        catch
        {
            Updating = false;
            UpdateNote = "직접 받기";
            MenuChanged?.Invoke();
            OpenReleasePage();
        }
    }

    private static void OpenReleasePage()
    {
        try { Process.Start(new ProcessStartInfo(ReleasePage) { UseShellExecute = true }); }
        catch { /* 브라우저가 없으면 할 수 있는 것이 없다. */ }
    }

    public static string? Uninstaller
    {
        get
        {
            var path = Path.Combine(AppContext.BaseDirectory, "unins000.exe");
            return File.Exists(path) ? path : null;
        }
    }

    public static bool StartUninstaller()
    {
        if (Uninstaller is not { } path) return false;
        try
        {
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
            return true;
        }
        catch
        {
            return false;
        }
    }

    // MARK: 웹뷰

    private async Task InitWebAsync()
    {
        var env = await CoreWebView2Environment.CreateAsync(null, Path.Combine(DataDir, "webview"),
            new CoreWebView2EnvironmentOptions("--autoplay-policy=no-user-gesture-required"));
        await web.EnsureCoreWebView2Async(env);
        web.CoreWebView2.Settings.AreDefaultContextMenusEnabled = false;
        web.CoreWebView2.Settings.AreDevToolsEnabled = Debugging;
        web.CoreWebView2.Settings.IsStatusBarEnabled = false;
        web.CoreWebView2.WebMessageReceived += OnWebMessage;
        // 맥 셸의 커스텀 스킴에 해당하는 것. file:// 로 열면 ES 모듈 import 가 막힌다.
        web.CoreWebView2.SetVirtualHostNameToFolderMapping(
            "cupid.local", Path.Combine(AppContext.BaseDirectory, "web"), CoreWebView2HostResourceAccessKind.Allow);
        await web.CoreWebView2.AddScriptToExecuteOnDocumentCreatedAsync(BridgeScript());
        web.CoreWebView2.Navigate("https://cupid.local/renderer/index.html");
        ready = true;
        pointerTimer.Start();
    }

    private static string SavedStateLiteral()
    {
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllText(StatePath));
            return JsonSerializer.Serialize(doc.RootElement);
        }
        catch
        {
            return "null";
        }
    }

    /// <summary>맥 셸과 <b>같은 모양</b>의 다리.</summary>
    private static string BridgeScript() => $$"""
        (() => {
          const post = (m) => window.chrome.webview.postMessage(m)
          const hook = (name) => (handler) => { window[name] = handler }
          // 렌더러는 CSS 픽셀로 말하고 커서는 실제 픽셀로 온다. 여기서 실제 픽셀로 바꿔 보낸다.
          const real = () => window.devicePixelRatio || 1
          let secret = {{Js(Vault.Read())}}
          window.sneaky = {
            platform: 'win',
            getSecret: () => Promise.resolve(secret),
            setSecret: (s) => { secret = s ?? null; post({ type: 'secret', value: secret }) },
            getState: () => Promise.resolve({{SavedStateLiteral()}}),
            saveState: (s) => post({ type: 'state', json: JSON.stringify(s) }),
            setHits: (list) => { const k = real(); post({ type: 'hits', list: list.map((r) => ({ x: r.x * k, y: r.y * k, w: r.w * k, h: r.h * k })) }) },
            setKeyboard: (on) => post({ type: 'keyboard', on: !!on }),
            capture: (on) => post({ type: 'capture', on: !!on }),
            setMenu: (m) => post({ type: 'menu', menu: m }),
            copy: (text) => post({ type: 'copy', text: String(text) }),
            ready: () => post({ type: 'ready' }),
            onRoom: hook('__cupidRoom'),
            onMenu: hook('__cupidMenu'),
          }
          window.addEventListener('error', (e) => post({ type: 'log', text: `${e.message} (${e.filename}:${e.lineno})` }))
          window.addEventListener('unhandledrejection', (e) => post({ type: 'log', text: `reject ${e.reason}` }))
          console.error = (...args) => post({ type: 'log', text: args.join(' ') })
        })()
        """;

    private void Call(string name, params object?[] arguments)
    {
        if (!ready) return;
        var list = string.Join(", ", arguments.Select(Js));
        _ = web.ExecuteScriptAsync($"window.{name} && window.{name}({list})");
    }

    // MARK: 렌더러에서 오는 것

    private static string? Str(JsonElement body, string name) =>
        body.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static double Num(JsonElement body, string name) =>
        body.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number ? value.GetDouble() : 0;

    private static bool Bool(JsonElement body, string name) =>
        body.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True;

    private void OnWebMessage(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        try
        {
            var message = JsonDocument.Parse(e.WebMessageAsJson).RootElement;
            switch (Str(message, "type"))
            {
                case "log":
                    DebugLog($"[web] {Str(message, "text")}");
                    break;
                case "ready":
                    lastRoom = "";
                    Place();
                    break;
                case "state":
                    if (Str(message, "json") is { } json)
                    {
                        Directory.CreateDirectory(DataDir);
                        File.WriteAllText(StatePath, json);
                    }
                    break;
                case "secret":
                    Vault.Write(Str(message, "value"));
                    break;
                case "hits":
                    hits = message.GetProperty("list").EnumerateArray()
                        .Select(r => new RectangleF((float)Num(r, "x"), (float)Num(r, "y"), (float)Num(r, "w"), (float)Num(r, "h")))
                        .ToList();
                    DebugLog($"누를 자리 {hits.Count}개");
                    CheckPointer();
                    break;
                case "capture":
                    capturing = Bool(message, "on");
                    CheckPointer();
                    break;
                case "keyboard":
                    SetKeyboard(Bool(message, "on"));
                    break;
                case "menu":
                    if (message.TryGetProperty("menu", out var given) && given.ValueKind == JsonValueKind.Object)
                        menuState = given.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.Clone());
                    MenuChanged?.Invoke();
                    break;
                case "copy":
                    if (Str(message, "text") is { } text) Clipboard.SetText(text);
                    break;
            }
        }
        catch (Exception error)
        {
            DebugLog($"메시지 처리 실패 {error.Message}");
        }
    }
}
