// GameSpecTester native helpers (C# 5 compatible - compiled at runtime by Add-Type on Windows PowerShell 5.1)
// Hot-path sampling lives here so the monitor steals as little CPU from the game as possible.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

namespace GST
{
    public class ProcSample
    {
        public int Alive;
        public int Readable;          // processes whose CPU times we could read
        public int MainPid;
        public string MainName = "";
        public double CpuDeltaSec;    // CPU seconds consumed since previous call (all tracked processes)
        public double MaxThreadDeltaSec; // CPU seconds of the single busiest thread since previous call
        public long WorkingSet;
        public long PrivateBytes;
        public int Threads;
        public double IoReadDelta;    // bytes since previous call
        public double IoWriteDelta;
    }

    public class GpuSample
    {
        public bool Ok;
        public double ProcUtil3D;       // % of the 3D engine used by tracked processes
        public double ProcUtilMax;      // % of the busiest engine type used by tracked processes
        public double TotalUtil3D;      // % of the 3D engine, all processes
        public double ProcDedicated;    // bytes
        public double ProcShared;       // bytes
        public double AdapterDedicated; // bytes, busiest adapter, all processes
        public string Error = "";
    }

    public class FrameData
    {
        public double[] T = new double[0];        // seconds since capture start
        public double[] Ft = new double[0];       // frame time, ms
        public double[] GpuBusy = new double[0];  // ms (NaN when unavailable)
        public double[] CpuBusy = new double[0];  // ms (NaN when unavailable)
        public string App = "";
        public int Pid;
        public string Runtime = "";
        public string PresentMode = "";
        public string FtColumn = "";
        public string TimeColumn = "";
        public int TotalRows;
        public int MatchedRows;
        public string Error = "";
    }

    public class FrameStats
    {
        public int Frames;
        public double DurationSec;
        public double AvgFps;
        public double MedianFps;
        public double P1LowFps;     // FPS at the 99th percentile frame time
        public double P01LowFps;    // FPS at the 99.9th percentile frame time
        public double MaxFrameMs;
        public double GpuBusyRatio = -1; // share of frame time the GPU was busy (0..1), -1 = unavailable
        public double CpuBusyRatio = -1;
        public double[] SecT = new double[0];
        public double[] SecFps = new double[0];
    }

    public static class Native
    {
        const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
        const uint THREAD_QUERY_LIMITED_INFORMATION = 0x0800;
        const uint TH32CS_SNAPPROCESS = 0x2;

        [StructLayout(LayoutKind.Sequential)]
        struct IO_COUNTERS { public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes; }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct PROCESSENTRY32
        {
            public uint dwSize; public uint cntUsage; public uint th32ProcessID; public IntPtr th32DefaultHeapID;
            public uint th32ModuleID; public uint cntThreads; public uint th32ParentProcessID; public int pcPriClassBase;
            public uint dwFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
        }

        [StructLayout(LayoutKind.Sequential)]
        class MEMORYSTATUSEX
        {
            public uint dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));
            public uint dwMemoryLoad; public ulong ullTotalPhys; public ulong ullAvailPhys; public ulong ullTotalPageFile;
            public ulong ullAvailPageFile; public ulong ullTotalVirtual; public ulong ullAvailVirtual; public ulong ullAvailExtendedVirtual;
        }

        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenThread(uint access, bool inherit, int tid);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll")] static extern bool GetProcessTimes(IntPtr h, out long creation, out long exit, out long kernel, out long user);
        [DllImport("kernel32.dll")] static extern bool GetThreadTimes(IntPtr h, out long creation, out long exit, out long kernel, out long user);
        [DllImport("kernel32.dll")] static extern bool GetProcessIoCounters(IntPtr h, out IO_COUNTERS c);
        [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
        [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx([In, Out] MEMORYSTATUSEX b);
        [DllImport("kernel32.dll")] static extern bool IsWow64Process(IntPtr h, out bool wow64);
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32FirstW")] static extern bool Process32First(IntPtr h, ref PROCESSENTRY32 e);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32NextW")] static extern bool Process32Next(IntPtr h, ref PROCESSENTRY32 e);

        static readonly IntPtr INVALID = new IntPtr(-1);

        // ------------------------------------------------------------------ process discovery
        static string StripExe(string s)
        {
            if (s == null) return "";
            s = s.Trim().ToLowerInvariant();
            if (s.EndsWith(".exe")) s = s.Substring(0, s.Length - 4);
            return s;
        }

        /// Returns every pid whose exe name matches one of exeNames, every pid in roots that is still alive,
        /// and all of their descendants. Pids in exclude (and their descendants) are never returned.
        public static int[] FindTree(string[] exeNames, int[] roots, int[] exclude)
        {
            var names = new HashSet<string>();
            if (exeNames != null) foreach (string n in exeNames) { string x = StripExe(n); if (x.Length > 0) names.Add(x); }
            var rootSet = new HashSet<int>(); if (roots != null) foreach (int r in roots) rootSet.Add(r);
            var ex = new HashSet<int>(); if (exclude != null) foreach (int r in exclude) ex.Add(r);

            var parent = new Dictionary<int, int>();
            var result = new HashSet<int>();
            IntPtr snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
            if (snap == INVALID || snap == IntPtr.Zero) return new int[0];
            try
            {
                var e = new PROCESSENTRY32(); e.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32));
                if (Process32First(snap, ref e))
                {
                    do
                    {
                        int pid = (int)e.th32ProcessID;
                        if (pid == 0) continue;
                        parent[pid] = (int)e.th32ParentProcessID;
                        if (ex.Contains(pid)) continue;
                        if (rootSet.Contains(pid) || names.Contains(StripExe(e.szExeFile))) result.Add(pid);
                    } while (Process32Next(snap, ref e));
                }
            }
            finally { CloseHandle(snap); }

            bool grew = true; int guard = 0;
            while (grew && guard++ < 64)
            {
                grew = false;
                foreach (KeyValuePair<int, int> kv in parent)
                {
                    if (result.Contains(kv.Key) || ex.Contains(kv.Key)) continue;
                    if (result.Contains(kv.Value)) { result.Add(kv.Key); grew = true; }
                }
            }
            var arr = new int[result.Count]; result.CopyTo(arr); Array.Sort(arr);
            return arr;
        }

        // ------------------------------------------------------------------ process sampling
        class ProcState { public long Creation; public double Cpu; public double IoR; public double IoW; }
        static Dictionary<int, ProcState> lastProc = new Dictionary<int, ProcState>();
        static Dictionary<long, double> lastThread = new Dictionary<long, double>();

        public static void ResetSampling()
        {
            lastProc = new Dictionary<int, ProcState>();
            lastThread = new Dictionary<long, double>();
            lastEng = new Dictionary<string, CounterSample>();
        }

        public static ProcSample SampleProcs(int[] pids, bool threadDetail)
        {
            var r = new ProcSample();
            var curProc = new Dictionary<int, ProcState>();
            var curThread = new Dictionary<long, double>();
            long bestWs = -1;
            if (pids == null) pids = new int[0];

            foreach (int pid in pids)
            {
                Process p = null;
                IntPtr h = IntPtr.Zero;
                try
                {
                    try { p = Process.GetProcessById(pid); } catch { continue; }
                    h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
                    long c = 0, e = 0, k = 0, u = 0;
                    bool gotTimes = (h != IntPtr.Zero) && GetProcessTimes(h, out c, out e, out k, out u);
                    if (gotTimes && e != 0) continue; // exited
                    r.Alive++;

                    long ws = 0, pb = 0; int tc = 0; string nm = "";
                    try { ws = p.WorkingSet64; pb = p.PrivateMemorySize64; nm = p.ProcessName; } catch { }
                    r.WorkingSet += ws; r.PrivateBytes += pb;
                    if (ws > bestWs) { bestWs = ws; r.MainPid = pid; r.MainName = nm; }

                    if (gotTimes)
                    {
                        r.Readable++;
                        var st = new ProcState(); st.Creation = c; st.Cpu = (k + u) / 1e7;
                        IO_COUNTERS io;
                        if (GetProcessIoCounters(h, out io)) { st.IoR = io.ReadBytes; st.IoW = io.WriteBytes; }
                        ProcState prev;
                        if (lastProc.TryGetValue(pid, out prev) && prev.Creation == c)
                        {
                            if (st.Cpu > prev.Cpu) r.CpuDeltaSec += st.Cpu - prev.Cpu;
                            if (st.IoR > prev.IoR) r.IoReadDelta += st.IoR - prev.IoR;
                            if (st.IoW > prev.IoW) r.IoWriteDelta += st.IoW - prev.IoW;
                        }
                        curProc[pid] = st;
                    }

                    ProcessThreadCollection threads = null;
                    try { threads = p.Threads; tc = threads.Count; } catch { }
                    r.Threads += tc;
                    if (threadDetail && threads != null)
                    {
                        foreach (ProcessThread t in threads)
                        {
                            int tid;
                            try { tid = t.Id; } catch { continue; }
                            IntPtr th = OpenThread(THREAD_QUERY_LIMITED_INFORMATION, false, tid);
                            if (th == IntPtr.Zero) continue;
                            try
                            {
                                long tc1, te, tk, tu;
                                if (!GetThreadTimes(th, out tc1, out te, out tk, out tu)) continue;
                                double tt = (tk + tu) / 1e7;
                                long key = ((long)pid << 32) | (uint)tid;
                                curThread[key] = tt;
                                double prevT;
                                if (lastThread.TryGetValue(key, out prevT))
                                {
                                    double d = tt - prevT;
                                    if (d > r.MaxThreadDeltaSec) r.MaxThreadDeltaSec = d;
                                }
                            }
                            finally { CloseHandle(th); }
                        }
                    }
                }
                catch { }
                finally
                {
                    if (h != IntPtr.Zero) CloseHandle(h);
                    if (p != null) p.Dispose();
                }
            }
            lastProc = curProc;
            if (threadDetail) lastThread = curThread;
            return r;
        }

        /// 1 = 64-bit process, 0 = 32-bit process, -1 = unknown
        public static int Is64BitProcess(int pid)
        {
            if (!Environment.Is64BitOperatingSystem) return 0;
            IntPtr h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (h == IntPtr.Zero) return -1;
            try { bool wow; if (!IsWow64Process(h, out wow)) return -1; return wow ? 0 : 1; }
            finally { CloseHandle(h); }
        }

        // ------------------------------------------------------------------ system-wide
        /// [idleSeconds, totalSeconds] summed over all logical processors
        public static double[] SystemTimes()
        {
            long i, k, u;
            if (!GetSystemTimes(out i, out k, out u)) return new double[] { 0, 0 };
            return new double[] { i / 1e7, (k + u) / 1e7 }; // kernel time already includes idle
        }

        /// [totalPhysBytes, availPhysBytes, commitLimitBytes, commitAvailBytes]
        public static double[] MemoryStatus()
        {
            var m = new MEMORYSTATUSEX();
            if (!GlobalMemoryStatusEx(m)) return new double[] { 0, 0, 0, 0 };
            return new double[] { m.ullTotalPhys, m.ullAvailPhys, m.ullTotalPageFile, m.ullAvailPageFile };
        }

        // ------------------------------------------------------------------ GPU (Windows "GPU Engine" / "GPU Process Memory" counters)
        static PerformanceCounterCategory catEng, catProcMem, catAdMem;
        static Dictionary<string, CounterSample> lastEng = new Dictionary<string, CounterSample>();
        static readonly Regex rxPid = new Regex(@"^pid_(\d+)_", RegexOptions.Compiled);
        static readonly Regex rxEng = new Regex(@"engtype_(.+)$", RegexOptions.Compiled);

        public static GpuSample SampleGpu(int[] pids)
        {
            var g = new GpuSample();
            try
            {
                if (catEng == null)
                {
                    catEng = new PerformanceCounterCategory("GPU Engine");
                    catProcMem = new PerformanceCounterCategory("GPU Process Memory");
                    catAdMem = new PerformanceCounterCategory("GPU Adapter Memory");
                }
                var set = new HashSet<int>(); if (pids != null) foreach (int p in pids) set.Add(p);

                InstanceDataCollectionCollection data = catEng.ReadCategory();
                var cur = new Dictionary<string, CounterSample>();
                var byType = new Dictionary<string, double>();
                if (data.Contains("Utilization Percentage"))
                {
                    InstanceDataCollection idc = data["Utilization Percentage"];
                    foreach (InstanceData d in idc.Values)
                    {
                        string name = d.InstanceName;
                        CounterSample s = d.Sample;
                        cur[name] = s;
                        CounterSample prev;
                        if (!lastEng.TryGetValue(name, out prev)) continue;
                        float v;
                        try { v = CounterSample.Calculate(prev, s); } catch { continue; }
                        if (float.IsNaN(v) || float.IsInfinity(v) || v <= 0) continue;
                        Match me = rxEng.Match(name);
                        string et = me.Success ? me.Groups[1].Value : "?";
                        if (et == "3D") g.TotalUtil3D += v;
                        Match mp = rxPid.Match(name);
                        int pid = mp.Success ? int.Parse(mp.Groups[1].Value) : -1;
                        if (set.Contains(pid)) { double x; byType.TryGetValue(et, out x); byType[et] = x + v; }
                    }
                }
                lastEng = cur;
                double v3d; byType.TryGetValue("3D", out v3d);
                g.ProcUtil3D = Math.Min(100.0, v3d);
                double mx = 0; foreach (double v in byType.Values) if (v > mx) mx = v;
                g.ProcUtilMax = Math.Min(100.0, mx);
                g.TotalUtil3D = Math.Min(100.0, g.TotalUtil3D);

                InstanceDataCollectionCollection pm = catProcMem.ReadCategory();
                if (pm.Contains("Dedicated Usage"))
                    foreach (InstanceData d in pm["Dedicated Usage"].Values)
                    {
                        Match mp = rxPid.Match(d.InstanceName);
                        if (mp.Success && set.Contains(int.Parse(mp.Groups[1].Value))) g.ProcDedicated += d.RawValue;
                    }
                if (pm.Contains("Shared Usage"))
                    foreach (InstanceData d in pm["Shared Usage"].Values)
                    {
                        Match mp = rxPid.Match(d.InstanceName);
                        if (mp.Success && set.Contains(int.Parse(mp.Groups[1].Value))) g.ProcShared += d.RawValue;
                    }

                InstanceDataCollectionCollection am = catAdMem.ReadCategory();
                if (am.Contains("Dedicated Usage"))
                    foreach (InstanceData d in am["Dedicated Usage"].Values)
                        if (d.RawValue > g.AdapterDedicated) g.AdapterDedicated = d.RawValue;

                g.Ok = true;
            }
            catch (Exception ex) { g.Ok = false; g.Error = ex.Message; }
            return g;
        }

        // ------------------------------------------------------------------ PresentMon CSV parsing
        static int Col(Dictionary<string, int> idx, params string[] names)
        {
            foreach (string n in names) { int i; if (idx.TryGetValue(n, out i)) return i; }
            return -1;
        }

        static double Num(string[] parts, int i)
        {
            if (i < 0 || i >= parts.Length) return double.NaN;
            double v;
            if (double.TryParse(parts[i], NumberStyles.Float, CultureInfo.InvariantCulture, out v)) return v;
            return double.NaN;
        }

        class Group
        {
            public string App = ""; public int Pid; public string Runtime = ""; public string Mode = "";
            public List<double> T = new List<double>(); public List<double> Ft = new List<double>();
            public List<double> Gb = new List<double>(); public List<double> Cb = new List<double>();
        }

        /// Reads a PresentMon (1.x or 2.x) capture and returns the frames of the busiest swap chain
        /// belonging to one of the given pids / exe names.
        public static FrameData ParseFrames(string path, int[] pids, string[] names)
        {
            var fd = new FrameData();
            try
            {
                var pidSet = new HashSet<int>(); if (pids != null) foreach (int p in pids) pidSet.Add(p);
                var nameSet = new HashSet<string>(); if (names != null) foreach (string n in names) { string x = StripExe(n); if (x.Length > 0) nameSet.Add(x); }
                var groups = new Dictionary<string, Group>();

                using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var sr = new StreamReader(fs))
                {
                    string header = sr.ReadLine();
                    if (header == null) { fd.Error = "empty file"; return fd; }
                    string[] hp = header.Split(',');
                    var idx = new Dictionary<string, int>();
                    for (int i = 0; i < hp.Length; i++) { string k = hp[i].Trim().Trim('"').ToLowerInvariant(); if (!idx.ContainsKey(k)) idx[k] = i; }

                    int cApp = Col(idx, "application"), cPid = Col(idx, "processid"), cSwap = Col(idx, "swapchainaddress");
                    int cRt = Col(idx, "presentruntime", "runtime"), cMode = Col(idx, "presentmode");
                    int cFt = Col(idx, "msbetweenpresents", "frametime", "msbetweenappstart");
                    int cCb = Col(idx, "mscpubusy", "cpubusy"), cCw = Col(idx, "mscpuwait", "cpuwait");
                    int cGb = Col(idx, "msgpubusy", "gpubusy", "msgpuactive");
                    // 2.3.x writes TimeInMs / CPUStartTimeInMs, earlier 2.x CPUStartTime, 1.x TimeInSeconds (unit is auto-detected below)
                    int cT = Col(idx, "timeinms", "cpustarttimeinms", "cpustarttime", "timeinseconds");
                    if (cFt >= 0) fd.FtColumn = hp[cFt].Trim(); else if (cCb >= 0 && cCw >= 0) fd.FtColumn = "CPUBusy+CPUWait";
                    else { fd.Error = "no frame-time column found in: " + header; return fd; }
                    if (cT >= 0) fd.TimeColumn = hp[cT].Trim();

                    string line;
                    while ((line = sr.ReadLine()) != null)
                    {
                        if (line.Length == 0) continue;
                        string[] p = line.Split(',');
                        if (p.Length < hp.Length - 2) continue; // partial trailing line
                        fd.TotalRows++;
                        int pid = -1; if (cPid >= 0 && cPid < p.Length) int.TryParse(p[cPid], out pid);
                        string app = (cApp >= 0 && cApp < p.Length) ? p[cApp] : "";
                        if (!(pidSet.Contains(pid) || nameSet.Contains(StripExe(app)))) continue;

                        double ft = cFt >= 0 ? Num(p, cFt) : Num(p, cCb) + Num(p, cCw);
                        if (double.IsNaN(ft) || ft <= 0) continue;
                        string key = pid + "|" + ((cSwap >= 0 && cSwap < p.Length) ? p[cSwap] : "");
                        Group g;
                        if (!groups.TryGetValue(key, out g))
                        {
                            g = new Group(); g.App = app; g.Pid = pid;
                            if (cRt >= 0 && cRt < p.Length) g.Runtime = p[cRt];
                            groups[key] = g;
                        }
                        if (cMode >= 0 && cMode < p.Length) g.Mode = p[cMode];
                        g.T.Add(Num(p, cT)); g.Ft.Add(ft); g.Gb.Add(Num(p, cGb)); g.Cb.Add(Num(p, cCb));
                        fd.MatchedRows++;
                    }
                }

                Group best = null;
                foreach (Group g in groups.Values) if (best == null || g.Ft.Count > best.Ft.Count) best = g;
                if (best == null || best.Ft.Count < 2) { fd.Error = "no frames from the target process were captured"; return fd; }

                int nF = best.Ft.Count;
                double[] t = new double[nF];
                double sumFt = 0; for (int i = 1; i < nF; i++) sumFt += best.Ft[i];
                double span = best.T[nF - 1] - best.T[0];
                bool haveT = !double.IsNaN(span) && span > 0;
                if (haveT)
                {
                    // Unit auto-detection: compare the time-column span against the summed frame times (ms).
                    bool seconds = (sumFt / span) > 30.0;
                    for (int i = 0; i < nF; i++) t[i] = seconds ? best.T[i] : best.T[i] / 1000.0;
                }
                else
                {
                    double acc = 0;
                    for (int i = 0; i < nF; i++) { acc += best.Ft[i]; t[i] = acc / 1000.0; }
                    fd.TimeColumn = "(accumulated frame time)";
                }
                fd.T = t; fd.Ft = best.Ft.ToArray(); fd.GpuBusy = best.Gb.ToArray(); fd.CpuBusy = best.Cb.ToArray();
                fd.App = best.App; fd.Pid = best.Pid; fd.Runtime = best.Runtime; fd.PresentMode = best.Mode;
            }
            catch (Exception ex) { fd.Error = ex.Message; }
            return fd;
        }

        static double Pct(double[] sorted, double p)
        {
            if (sorted.Length == 0) return double.NaN;
            double rank = p / 100.0 * (sorted.Length - 1);
            int lo = (int)Math.Floor(rank), hi = (int)Math.Ceiling(rank);
            if (lo == hi) return sorted[lo];
            return sorted[lo] + (sorted[hi] - sorted[lo]) * (rank - lo);
        }

        public static FrameStats ComputeFrameStats(FrameData f, double fromSec, double toSec)
        {
            var s = new FrameStats();
            var ft = new List<double>();
            double sumGb = 0, sumCb = 0, sumFtGb = 0, sumFtCb = 0;
            var buckets = new SortedDictionary<int, int>();
            for (int i = 0; i < f.Ft.Length; i++)
            {
                double t = f.T[i];
                if (t < fromSec || t > toSec) continue;
                ft.Add(f.Ft[i]);
                if (!double.IsNaN(f.GpuBusy[i])) { sumGb += f.GpuBusy[i]; sumFtGb += f.Ft[i]; }
                if (!double.IsNaN(f.CpuBusy[i])) { sumCb += f.CpuBusy[i]; sumFtCb += f.Ft[i]; }
                int b = (int)Math.Floor(t);
                int c; buckets.TryGetValue(b, out c); buckets[b] = c + 1;
            }
            s.Frames = ft.Count;
            if (ft.Count < 2) return s;
            double total = 0; foreach (double x in ft) total += x;
            s.DurationSec = total / 1000.0;
            s.AvgFps = ft.Count / s.DurationSec;
            double[] sorted = ft.ToArray(); Array.Sort(sorted);
            s.MedianFps = 1000.0 / Pct(sorted, 50);
            s.P1LowFps = 1000.0 / Pct(sorted, 99);
            s.P01LowFps = 1000.0 / Pct(sorted, 99.9);
            s.MaxFrameMs = sorted[sorted.Length - 1];
            if (sumFtGb > 0) s.GpuBusyRatio = Math.Min(1.0, sumGb / sumFtGb);
            if (sumFtCb > 0) s.CpuBusyRatio = Math.Min(1.0, sumCb / sumFtCb);

            // per-second FPS series; first and last buckets are partial, so drop them
            var st = new List<double>(); var sf = new List<double>();
            int n = 0, last = buckets.Count - 1;
            foreach (KeyValuePair<int, int> kv in buckets)
            {
                if (n != 0 && n != last) { st.Add(kv.Key); sf.Add(kv.Value); }
                n++;
            }
            s.SecT = st.ToArray(); s.SecFps = sf.ToArray();
            return s;
        }
    }
}
