<#
.SYNOPSIS
  Browser-level CDP 时区/语言零竞态覆盖助手（v3 隐蔽版）：
  通过 Browser WebSocket + Target.setAutoAttach(waitForDebuggerOnStart=true, flatten=true)
  在任意 page / 弹窗 / 跨域 iframe(OOPIF) / Web Worker / Service Worker 执行第一行 JS 前
  下发 Emulation.setTimezoneOverride / setLocaleOverride，随后放行。
  注意：全程不调用 Runtime.enable，也不向页面/iframe 注入 Runtime.evaluate，避免触发 CDP 自动化检测。

.EXAMPLE
  powershell -File web-tz-agent.ps1 -Port 51234 -Timezone America/Los_Angeles -Locale en-US -NavigateUrl https://claude403.com/check/ -ReadyFile runtime\tz-ready -LogPath logs\tz-agent.log
#>
param(
    [Parameter(Mandatory = $true)][int]$Port,
    [Parameter(Mandatory = $true)][string]$Timezone,
    [string]$Locale = 'en-US',
    [string]$NavigateUrl = '',
    [string]$ReadyFile = '',
    [string]$LogPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

$csharp = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.WebSockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

public static class DedicatedCdpTzAgent
{
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 16 * 1024 * 1024 };

    private static void Log(string logPath, string msg)
    {
        if (string.IsNullOrEmpty(logPath)) return;
        try
        {
            string dir = Path.GetDirectoryName(logPath);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
            string line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + msg + "\r\n";
            File.AppendAllText(logPath, line, new UTF8Encoding(false));
        }
        catch { }
    }

    private static void WriteReady(string readyFile, string content)
    {
        if (string.IsNullOrEmpty(readyFile)) return;
        try
        {
            string dir = Path.GetDirectoryName(readyFile);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
            File.WriteAllText(readyFile, content, new UTF8Encoding(false));
        }
        catch { }
    }

    private static string GetBrowserWsUrl(int port)
    {
        string url = "http://127.0.0.1:" + port + "/json/version";
        var req = (HttpWebRequest)WebRequest.Create(url);
        req.Proxy = null;
        req.Timeout = 2000;
        req.ReadWriteTimeout = 2000;
        using (var resp = (HttpWebResponse)req.GetResponse())
        using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
        {
            string body = sr.ReadToEnd();
            var dict = Json.Deserialize<Dictionary<string, object>>(body);
            if (dict != null && dict.ContainsKey("webSocketDebuggerUrl") && dict["webSocketDebuggerUrl"] != null)
            {
                return dict["webSocketDebuggerUrl"].ToString();
            }
        }
        return null;
    }

    private static async Task SendObjAsync(ClientWebSocket ws, Dictionary<string, object> payload, CancellationToken ct)
    {
        string text = Json.Serialize(payload);
        byte[] bytes = Encoding.UTF8.GetBytes(text);
        await ws.SendAsync(new ArraySegment<byte>(bytes), WebSocketMessageType.Text, true, ct).ConfigureAwait(false);
    }

    private static async Task<string> ReceiveTextAsync(ClientWebSocket ws, byte[] buffer, CancellationToken ct)
    {
        using (var ms = new MemoryStream())
        {
            while (true)
            {
                var res = await ws.ReceiveAsync(new ArraySegment<byte>(buffer), ct).ConfigureAwait(false);
                if (res.MessageType == WebSocketMessageType.Close) return null;
                if (res.Count > 0) ms.Write(buffer, 0, res.Count);
                if (res.EndOfMessage) break;
            }
            return Encoding.UTF8.GetString(ms.ToArray());
        }
    }

    private static bool IsEmulatableType(string targetType)
    {
        return targetType == "page"
            || targetType == "iframe"
            || targetType == "worker"
            || targetType == "shared_worker"
            || targetType == "service_worker"
            || targetType == "background_page";
    }

    public static int Run(int port, string timezone, string locale, string navigateUrl, string readyFile, string logPath)
    {
        try
        {
            return RunAsync(port, timezone, locale, navigateUrl, readyFile, logPath).GetAwaiter().GetResult();
        }
        catch (Exception ex)
        {
            Log(logPath, "ERR fatal: " + ex.Message);
            return 1;
        }
    }

    private static async Task<int> RunAsync(int port, string timezone, string locale, string navigateUrl, string readyFile, string logPath)
    {
        string wsUrl = null;
        DateTime deadline = DateTime.UtcNow.AddSeconds(15);
        while (DateTime.UtcNow < deadline)
        {
            try
            {
                wsUrl = GetBrowserWsUrl(port);
                if (!string.IsNullOrEmpty(wsUrl)) break;
            }
            catch { }
            await Task.Delay(100).ConfigureAwait(false);
        }

        if (string.IsNullOrEmpty(wsUrl))
        {
            Log(logPath, "ERR CDP /json/version timeout on port " + port);
            return 1;
        }

        Log(logPath, "start port=" + port + " tz=" + timezone + " locale=" + locale);

        using (var ws = new ClientWebSocket())
        using (var cts = new CancellationTokenSource())
        {
            ws.Options.Proxy = null;
            ws.Options.KeepAliveInterval = TimeSpan.FromSeconds(20);
            await ws.ConnectAsync(new Uri(wsUrl), cts.Token).ConfigureAwait(false);

            int nextId = 1;
            bool readyWritten = false;
            int navReadyCmdId = -1;
            string navPageSessionId = null;
            var configuredTargets = new HashSet<string>();
            var pendingTzCmd = new Dictionary<int, string>();

            Func<string, Dictionary<string, object>, string, Task<int>> sendCmd = async (method, prms, sessionId) =>
            {
                int id = nextId++;
                var msg = new Dictionary<string, object>
                {
                    { "id", id },
                    { "method", method }
                };
                if (prms != null) msg["params"] = prms;
                if (!string.IsNullOrEmpty(sessionId)) msg["sessionId"] = sessionId;
                await SendObjAsync(ws, msg, cts.Token).ConfigureAwait(false);
                return id;
            };

            // 1) Enable browser-level auto-attach (flatten + waitForDebuggerOnStart)
            await sendCmd("Target.setAutoAttach", new Dictionary<string, object>
            {
                { "autoAttach", true },
                { "waitForDebuggerOnStart", true },
                { "flatten", true }
            }, null).ConfigureAwait(false);

            // 2) Enumerate any existing targets already created before connect
            int getTargetsId = await sendCmd("Target.getTargets", new Dictionary<string, object>(), null).ConfigureAwait(false);

            var recvBuf = new byte[65536];
            while (ws.State == WebSocketState.Open)
            {
                string raw = null;
                try
                {
                    raw = await ReceiveTextAsync(ws, recvBuf, cts.Token).ConfigureAwait(false);
                }
                catch
                {
                    break;
                }
                if (raw == null) break;

                Dictionary<string, object> msg = null;
                try { msg = Json.Deserialize<Dictionary<string, object>>(raw); } catch { continue; }
                if (msg == null) continue;

                // Handle command responses
                if (msg.ContainsKey("id") && msg["id"] != null)
                {
                    int respId = Convert.ToInt32(msg["id"]);
                    bool hasError = msg.ContainsKey("error") && msg["error"] != null;

                    if (pendingTzCmd.ContainsKey(respId))
                    {
                        string label = pendingTzCmd[respId];
                        pendingTzCmd.Remove(respId);
                        if (hasError)
                        {
                            var errDict = msg["error"] as Dictionary<string, object>;
                            string emsg = (errDict != null && errDict.ContainsKey("message") && errDict["message"] != null) ? errDict["message"].ToString() : "unknown";
                            if (emsg.IndexOf("Session with given id not found", StringComparison.OrdinalIgnoreCase) < 0)
                            {
                                Log(logPath, "ERR tz " + label + " => " + emsg);
                            }
                        }
                        else
                        {
                            Log(logPath, "ok tz " + label + " => " + timezone + "|" + locale);
                        }
                    }

                    if (!readyWritten && navReadyCmdId > 0 && respId == navReadyCmdId && !string.IsNullOrEmpty(navPageSessionId))
                    {
                        if (!hasError)
                        {
                            if (!string.IsNullOrEmpty(navigateUrl))
                            {
                                await sendCmd("Page.navigate", new Dictionary<string, object>
                                {
                                    { "url", navigateUrl }
                                }, navPageSessionId).ConfigureAwait(false);
                            }
                            WriteReady(readyFile, "ok|" + timezone + "|" + locale);
                            readyWritten = true;
                            Log(logPath, "ready navigated=" + navigateUrl);
                        }
                        else
                        {
                            Log(logPath, "ERR initial page timezone override failed; staying fail-closed");
                            return 2;
                        }
                    }
                    else if (respId == getTargetsId && msg.ContainsKey("result"))
                    {
                        var result = msg["result"] as Dictionary<string, object>;
                        if (result != null && result.ContainsKey("targetInfos"))
                        {
                            var infos = result["targetInfos"] as System.Collections.ArrayList;
                            if (infos != null)
                            {
                                foreach (var item in infos)
                                {
                                    var ti = item as Dictionary<string, object>;
                                    if (ti == null) continue;
                                    string tType = ti.ContainsKey("type") && ti["type"] != null ? ti["type"].ToString() : "";
                                    string tId = ti.ContainsKey("targetId") && ti["targetId"] != null ? ti["targetId"].ToString() : "";
                                    bool attached = ti.ContainsKey("attached") && ti["attached"] is bool && (bool)ti["attached"];
                                    if (!attached && !string.IsNullOrEmpty(tId) && IsEmulatableType(tType))
                                    {
                                        await sendCmd("Target.attachToTarget", new Dictionary<string, object>
                                        {
                                            { "targetId", tId },
                                            { "flatten", true }
                                        }, null).ConfigureAwait(false);
                                    }
                                }
                            }
                        }
                    }
                    continue;
                }

                // Handle CDP events
                string evMethod = msg.ContainsKey("method") && msg["method"] != null ? msg["method"].ToString() : "";
                if (evMethod == "Target.attachedToTarget" && msg.ContainsKey("params"))
                {
                    var p = msg["params"] as Dictionary<string, object>;
                    if (p == null) continue;
                    string sid = p.ContainsKey("sessionId") && p["sessionId"] != null ? p["sessionId"].ToString() : "";
                    if (string.IsNullOrEmpty(sid)) continue;

                    var ti = p.ContainsKey("targetInfo") ? p["targetInfo"] as Dictionary<string, object> : null;
                    string tType = (ti != null && ti.ContainsKey("type") && ti["type"] != null) ? ti["type"].ToString() : "";
                    string tId = (ti != null && ti.ContainsKey("targetId") && ti["targetId"] != null) ? ti["targetId"].ToString() : sid;
                    string tUrl = (ti != null && ti.ContainsKey("url") && ti["url"] != null) ? ti["url"].ToString() : "";
                    bool waiting = p.ContainsKey("waitingForDebugger") && p["waitingForDebugger"] is bool && (bool)p["waitingForDebugger"];

                    string dedupKey = tId + "|" + sid;
                    if (configuredTargets.Add(dedupKey) && IsEmulatableType(tType))
                    {
                        Log(logPath, "attach " + tType + " " + tUrl);

                        // Recursively auto-attach child OOPIF iframes & workers inside page/iframe
                        if (tType == "page" || tType == "iframe")
                        {
                            await sendCmd("Target.setAutoAttach", new Dictionary<string, object>
                            {
                                { "autoAttach", true },
                                { "waitForDebuggerOnStart", true },
                                { "flatten", true }
                            }, sid).ConfigureAwait(false);
                        }

                        int tzCmdId = await sendCmd("Emulation.setTimezoneOverride", new Dictionary<string, object>
                        {
                            { "timezoneId", timezone }
                        }, sid).ConfigureAwait(false);
                        pendingTzCmd[tzCmdId] = tType + " " + tUrl;

                        if (!string.IsNullOrEmpty(locale))
                        {
                            await sendCmd("Emulation.setLocaleOverride", new Dictionary<string, object>
                            {
                                { "locale", locale }
                            }, sid).ConfigureAwait(false);
                        }

                        // First page triggers ready + initial navigation AFTER tz override succeeds
                        if (!readyWritten && tType == "page" && navReadyCmdId < 0)
                        {
                            navReadyCmdId = tzCmdId;
                            navPageSessionId = sid;
                        }
                    }

                    // Resume paused target WITHOUT Runtime.enable or Runtime.evaluate
                    if (waiting)
                    {
                        await sendCmd("Runtime.runIfWaitingForDebugger", new Dictionary<string, object>(), sid).ConfigureAwait(false);
                    }
                }
            }
        }
        Log(logPath, "exit normal");
        return 0;
    }
}
'@

Add-Type -TypeDefinition $csharp -ReferencedAssemblies @('System.dll', 'System.Web.Extensions.dll') -ErrorAction Stop
$rc = [DedicatedCdpTzAgent]::Run($Port, $Timezone, $Locale, $NavigateUrl, $ReadyFile, $LogPath)
exit $rc
