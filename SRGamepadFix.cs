using System;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyVersion("0.1.0.0")]

static class SRGamepadFix
{
    const string Config = "cfgmgr32.dll", User = "user32.dll";
    static Guid hid = new Guid("4d1e55b2-f16f-11cf-88cb-001111000030");
    struct Key { public Guid format; public int id; }

    [DllImport(Config, CharSet = CharSet.Unicode)]
    static extern int CM_Locate_DevNode(out int node, string id, int flags);
    [DllImport(Config, CharSet = CharSet.Unicode)]
    static extern int CM_Get_DevNode_Property(int node, ref Key key, out int type, [Out] byte[] buffer, ref int size, int flags);
    [DllImport(Config, CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_List(ref Guid cls, string id, [Out] char[] paths, int length, int flags);
    [DllImport("xinput1_4.dll")]
    static extern int XInputGetCapabilities(int index, int flags, [Out] byte[] data);
    [DllImport(User)] static extern IntPtr GetForegroundWindow();
    [DllImport(User)] static extern int GetWindowThreadProcessId(IntPtr window, out int pid);
    [DllImport(User, CharSet = CharSet.Unicode)]
    static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport(User, CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr SendMessageTimeout(IntPtr window, int message, IntPtr kind, byte[] data,
        int flags, int timeout, out IntPtr result);

    // Bound all reads. A missing, oversized or unexpected property cancels this attempt.
    static byte[] Property(int node, string format, int id, int expected)
    {
        var key = new Key { format = new Guid(format), id = id };
        var buffer = new byte[4096];
        int size = buffer.Length, type;
        if (CM_Get_DevNode_Property(node, ref key, out type, buffer, ref size, 0) != 0 || type != expected)
            throw new InvalidOperationException();
        Array.Resize(ref buffer, size);
        return buffer;
    }

    static long Time(int node, int id)
    {
        return BitConverter.ToInt64(Property(node, "83da6326-97a6-4088-9453-a1923f573b29", id, 0x10), 0);
    }

    static string[] Strings(int node, int id)
    {
        string format = id == 9 ? "4340a6c5-93fa-4706-972c-7b648008a5a7" : "a45c254e-df1c-4efd-8020-67d146a850e0";
        return Encoding.Unicode.GetString(Property(node, format, id, 0x2012)).Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries);
    }

    static int Locate(string id, int flags = 0)
    {
        int node;
        if (String.IsNullOrEmpty(id) || CM_Locate_DevNode(out node, id, flags) != 0) throw new InvalidOperationException();
        return node;
    }

    static string PadPath(int usb, string model)
    {
        // Follow only unambiguous children of the bound USB device.
        string id = Strings(usb, 9).Single();
        while (id.StartsWith(@"USB\", StringComparison.OrdinalIgnoreCase))
            id = Strings(Locate(id), 9).Single();
        if (!id.StartsWith(@"HID\" + model + "&", StringComparison.OrdinalIgnoreCase) ||
            !Strings(Locate(id), 3).Contains("HID_DEVICE_SYSTEM_GAME")) return null;
        var paths = new char[1024];
        if (CM_Get_Device_Interface_List(ref hid, id, paths, paths.Length, 0) != 0) return null;
        return new string(paths).Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries).Single();
    }

    static int Owner(IntPtr window)
    {
        int pid;
        return GetWindowThreadProcessId(window, out pid) == 0 ? 0 : pid;
    }

    static IntPtr Target(int pid, string windowClass)
    {
        IntPtr found = IntPtr.Zero, window = IntPtr.Zero;
        for (int i = 0; i < 64; i++) {
            window = FindWindowEx(IntPtr.Zero, window, windowClass, null);
            if (window == IntPtr.Zero) return found;
            if (Owner(window) != pid) continue;
            if (found != IntPtr.Zero) return IntPtr.Zero;
            found = window;
        }
        return IntPtr.Zero;
    }

    static int Notify(IntPtr window, string path)
    {
        // DEV_BROADCAST_DEVICEINTERFACE_W: 3 DWORDs, HID GUID, UTF-16 path including NUL.
        var data = new byte[28 + (path.Length + 1) * 2];
        BitConverter.GetBytes(data.Length).CopyTo(data, 0);
        data[4] = 5; // DBT_DEVTYP_DEVICEINTERFACE
        hid.ToByteArray().CopyTo(data, 12);
        Encoding.Unicode.GetBytes(path).CopyTo(data, 28);
        IntPtr result;
        return SendMessageTimeout(window, 0x219, (IntPtr)0x8000, data, 0x22, 1500, out result) != IntPtr.Zero
            ? 0 : (Marshal.GetLastWin32Error() == 5 ? 5 : 4);
    }

    static void ShowResult(int result, long deadline)
    {
        using (var icon = new NotifyIcon { Icon = System.Drawing.SystemIcons.Information, Visible = true }) {
            icon.ShowBalloonTip(2000, "SRGamepadFix", result == 0 ? "已补发手柄接入通知" : "手柄接入通知发送失败",
                result == 0 ? ToolTipIcon.Info : ToolTipIcon.Warning);
            // Keep the icon alive and let the task's IgnoreNew policy absorb duplicates.
            long ms = (deadline - DateTime.UtcNow.ToFileTimeUtc()) / TimeSpan.TicksPerMillisecond + 1;
            System.Threading.Thread.Sleep((int)Math.Max(2000, Math.Min(3000, ms)));
        }
    }

    static int Main(string[] args)
    {
        try {
            int readyMs;
            if (args.Length != 6 || args.Any(String.IsNullOrWhiteSpace) || !int.TryParse(args[5], out readyMs) || readyMs < 10 || readyMs > 2000) return 2;
            string process = args[0], windowClass = args[1], receiver = args[2], model = args[3], port = args[4];
            IntPtr main = GetForegroundWindow();
            int pid = Owner(main);
            if (pid == 0) return 1;
            using (var game = Process.GetProcessById(pid)) {
                if (!String.Equals(game.ProcessName, process, StringComparison.OrdinalIgnoreCase) || game.MainWindowHandle != main) return 1;
                int standby = Locate(@"USB\" + receiver + "\\" + port, 1); // include disconnected nodes
                long removed = Time(standby, 103);
                long elapsed = (DateTime.UtcNow.ToFileTimeUtc() - removed) / TimeSpan.TicksPerMillisecond;
                if (elapsed < 0 || elapsed > 5000 || game.StartTime.ToFileTimeUtc() >= removed) return 2;
                if (elapsed < readyMs) System.Threading.Thread.Sleep(readyMs - (int)elapsed);
                int usb = Locate(@"USB\" + model + "\\" + port);
                long arrived = Time(usb, 102);
                long deadline = arrived + 3 * TimeSpan.TicksPerSecond;
                long now = DateTime.UtcNow.ToFileTimeUtc();
                if (arrived < removed || arrived - removed > TimeSpan.TicksPerSecond * 2 ||
                    now < arrived || now >= deadline || !Strings(standby, 37).Intersect(Strings(usb, 37)).Any()) return 2;

                IntPtr target = Target(pid, windowClass);
                if (target == IntPtr.Zero || target == main) return 1;
                var caps = new byte[20];
                if (Enumerable.Range(0, 4).Count(i => XInputGetCapabilities(i, 1, caps) == 0) != 1) return 3;
                string path = PadPath(usb, model);
                if (path == null || Time(usb, 102) != arrived) return 3;
                if (game.HasExited || GetForegroundWindow() != main || Owner(target) != pid) return 1;
                int result = Notify(target, path);
                ShowResult(result, deadline);
                return result;
            }
        } catch (InvalidOperationException) { return 2; }
          catch (ArgumentException) { return 2; }
          catch (System.ComponentModel.Win32Exception) { return 1; }
    }
}
