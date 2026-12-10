using System;
using System.Threading;
using System.Runtime.InteropServices;

public static class AFH
{
    // ---------------- HID ----------------
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr CreateFileW(string n, uint acc, uint share, IntPtr sa, uint disp, uint flags, IntPtr t);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool ReadFile(IntPtr h, byte[] b, uint n, out uint w, ref NativeOverlapped o);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetOverlappedResult(IntPtr h, ref NativeOverlapped o, out uint w, bool wait);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr CreateEventW(IntPtr a, bool manual, bool init, IntPtr name);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CancelIoEx(IntPtr h, IntPtr o);
    [DllImport("hid.dll", SetLastError = true)] public static extern bool HidD_GetPreparsedData(IntPtr h, out IntPtr pp);
    [DllImport("hid.dll", SetLastError = true)] public static extern bool HidD_FreePreparsedData(IntPtr pp);
    [DllImport("hid.dll", SetLastError = true)] public static extern int HidP_GetCaps(IntPtr pp, ref CAPS c);

    [StructLayout(LayoutKind.Sequential)]
    public struct CAPS
    {
        public ushort Usage, UsagePage, InputReportByteLength, OutputReportByteLength, FeatureReportByteLength;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 17)] public ushort[] Reserved;
        public ushort NumberLinkCollectionNodes, NumberInputButtonCaps, NumberInputValueCaps, NumberInputDataIndices;
        public ushort NumberOutputButtonCaps, NumberOutputValueCaps, NumberOutputDataIndices;
        public ushort NumberFeatureButtonCaps, NumberFeatureValueCaps, NumberFeatureDataIndices;
    }

    public static IntPtr HidOpenRead(string path)
    {
        return CreateFileW(path, 0x80000000u, 3u, IntPtr.Zero, 3u, 0x40000000u, IntPtr.Zero);
    }

    public static int HidUsagePage(IntPtr h)
    {
        IntPtr pp;
        int up = -1;
        if (HidD_GetPreparsedData(h, out pp))
        {
            CAPS c = new CAPS();
            if (HidP_GetCaps(pp, ref c) >= 0) up = c.UsagePage;
            HidD_FreePreparsedData(pp);
        }
        return up;
    }

    public static int HidInputLength(IntPtr h)
    {
        IntPtr pp;
        int len = 64;
        if (HidD_GetPreparsedData(h, out pp))
        {
            CAPS c = new CAPS();
            if (HidP_GetCaps(pp, ref c) >= 0 && c.InputReportByteLength > 0) len = c.InputReportByteLength;
            HidD_FreePreparsedData(pp);
        }
        return len;
    }

    // Buffer reused across calls: only one read is ever in flight, and a cancelled
    // IRP is drained before the buffer is handed to the next call.
    private static byte[] _readBuf;
    private static int _readBufLen = -1;

    public static byte[] HidRead(IntPtr h, IntPtr ev, int len, int ms, out int err)
    {
        if (_readBufLen != len || _readBuf == null) { _readBuf = new byte[len]; _readBufLen = len; }
        byte[] buf = _readBuf;

        NativeOverlapped ov = new NativeOverlapped();
        ov.EventHandle = ev;
        uint w;
        err = 0;
        bool ok = ReadFile(h, buf, (uint)len, out w, ref ov);
        if (!ok)
        {
            err = Marshal.GetLastWin32Error();
            if (err != 997) return null;
            if (WaitForSingleObject(ev, (uint)ms) != 0)
            {
                CancelIoEx(h, IntPtr.Zero);
                // wait for the aborted IRP to actually finish, otherwise the driver
                // could still write into _readBuf while the next call reuses it
                GetOverlappedResult(h, ref ov, out w, true);
                err = -2;
                return null;
            }
            if (!GetOverlappedResult(h, ref ov, out w, false)) { err = -3; return null; }
        }
        if (w == 0) return null;
        byte[] r = new byte[w];
        Array.Copy(buf, r, (int)w);
        return r;
    }

    // ---------------- Audio ----------------
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    public class MMDeviceEnumeratorComObject { }

    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IMMDeviceEnumerator
    {
        int EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice endpoint);
    }

    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IMMDevice
    {
        int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        int OpenPropertyStore(int access, out IntPtr properties);
        int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        int GetState(out int state);
    }

    [Guid("F8679F50-850A-41CF-9C72-430F290290C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IPolicyConfig
    {
        [PreserveSig] int GetMixFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr ppFormat);
        [PreserveSig] int GetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, bool bDefault, IntPtr ppFormat);
        [PreserveSig] int ResetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName);
        [PreserveSig] int SetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pEndpointFormat, IntPtr mixFormat);
        [PreserveSig] int GetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, bool bDefault, IntPtr pmftDefaultPeriod, IntPtr pmftMinimumPeriod);
        [PreserveSig] int SetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pmftPeriod);
        [PreserveSig] int GetShareMode([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pMode);
        [PreserveSig] int SetShareMode([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr mode);
        [PreserveSig] int GetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, bool bFxStore, IntPtr key, IntPtr pv);
        [PreserveSig] int SetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, bool bFxStore, IntPtr key, IntPtr pv);
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int role);
        [PreserveSig] int SetEndpointVisibility([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, bool bVisible);
    }

    [ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")]
    public class CPolicyConfigClient { }

    public static string GetDefaultRenderId(int role)
    {
        try
        {
            IMMDeviceEnumerator en = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
            IMMDevice dev;
            if (en.GetDefaultAudioEndpoint(0, role, out dev) != 0) return null;
            string id;
            if (dev.GetId(out id) != 0) return null;
            return id;
        }
        catch { return null; }
    }

    public static int SetDefault(string deviceId, int role)
    {
        try
        {
            IPolicyConfig pc = (IPolicyConfig)(new CPolicyConfigClient());
            return pc.SetDefaultEndpoint(deviceId, role);
        }
        catch (Exception) { return -1; }
    }
}