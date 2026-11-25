package com.proxytest.app;

import android.app.Activity;
import android.content.Context;
import android.graphics.Color;
import android.graphics.Typeface;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.ProxyInfo;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Process;
import android.util.Log;
import android.content.Intent;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Proxy;
import java.net.Socket;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Sends the same kind of request through several unrelated network stacks so you can check that
 * the per-UID transparent proxy catches all of them. Every Java request explicitly uses
 * Proxy.NO_PROXY: if it still reaches the upstream proxy, the interception happened in the kernel.
 */
public class MainActivity extends Activity {

    static {
        System.loadLibrary("nettest");
    }

    /** Raw socket HTTP GET implemented in C (jni/nettest.c). Returns raw response bytes or "NATIVE_ERROR ...". */
    static native byte[] nativeHttpGet(String host, int port, String path);

    private static final String TAG = "ProxyTest";
    private static final String DEFAULT_HTTP = "http://myip.ipip.net/";
    private static final String DEFAULT_HTTPS = "https://myip.ipip.net/";
    private static final Pattern IPV4 = Pattern.compile("\\b(\\d{1,3}(?:\\.\\d{1,3}){3})\\b");

    private final ExecutorService pool = Executors.newSingleThreadExecutor();
    private final Handler main = new Handler(Looper.getMainLooper());

    private EditText httpUrl, httpsUrl;
    private TextView info, log;
    private ScrollView scroll;
    private WebView webView;
    private Runnable webDone;
    private long webStart;

    private int dp(int v) { return Math.round(v * getResources().getDisplayMetrics().density); }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        scroll = new ScrollView(this);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        int pad = dp(14);
        root.setPadding(pad, pad, pad, pad);
        scroll.addView(root);
        scroll.setOnApplyWindowInsetsListener((v, insets) -> {
            v.setPadding(0, insets.getSystemWindowInsetTop(), 0, insets.getSystemWindowInsetBottom());
            return insets;
        });

        TextView title = new TextView(this);
        title.setText("Proxy Test");
        title.setTextSize(22);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        root.addView(title);

        info = new TextView(this);
        info.setTextSize(13);
        info.setTypeface(Typeface.MONOSPACE);
        info.setPadding(0, dp(6), 0, dp(6));
        root.addView(info);

        root.addView(label("HTTP 地址（测试 1、3、4 用）"));
        httpUrl = input(DEFAULT_HTTP);
        root.addView(httpUrl);
        root.addView(label("HTTPS 地址（测试 2、5 用）"));
        httpsUrl = input(DEFAULT_HTTPS);
        root.addView(httpsUrl);

        root.addView(button("▶ 全部测试（1 → 5）", v -> runAll()));
        root.addView(row(
                button("1 HttpURLConnection", v -> runOne(1)),
                button("2 HTTPS", v -> runOne(2))));
        root.addView(row(
                button("3 Java Socket", v -> runOne(3)),
                button("4 Native C", v -> runOne(4))));
        root.addView(row(
                button("5 WebView", v -> runWebView(null)),
                button("清空 / 刷新信息", v -> { log.setText(""); refreshInfo(); })));

        log = new TextView(this);
        log.setTextSize(12);
        log.setTypeface(Typeface.MONOSPACE);
        log.setTextIsSelectable(true);
        log.setPadding(0, dp(8), 0, dp(8));
        root.addView(log);

        root.addView(label("WebView（测试 5）"));
        webView = new WebView(this);
        webView.getSettings().setJavaScriptEnabled(true);
        webView.setWebViewClient(new WebViewClient() {
            @Override
            public void onPageFinished(WebView view, String url) {
                long ms = System.currentTimeMillis() - webStart;
                view.evaluateJavascript("document.body ? document.body.innerText : ''", value -> {
                    String text = value == null ? "" : value.replace("\\n", "\n").replace("\\\"", "\"");
                    if (text.startsWith("\"") && text.endsWith("\"") && text.length() >= 2) text = text.substring(1, text.length() - 1);
                    append("5 WebView", true, ms, "页面加载完成: " + url, text);
                    finishWeb();
                });
            }

            @Override
            public void onReceivedError(WebView view, WebResourceRequest req, WebResourceError error) {
                if (req.isForMainFrame()) {
                    long ms = System.currentTimeMillis() - webStart;
                    append("5 WebView", false, ms, "加载失败: " + error.getErrorCode() + " " + error.getDescription(), "");
                    finishWeb();
                }
            }
        });
        root.addView(webView, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(220)));

        setContentView(scroll);
        refreshInfo();
        maybeAutorun(getIntent());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        maybeAutorun(intent);
    }

    /** adb shell am start -n com.proxytest.app/.MainActivity --ez autorun true  (results also go to logcat tag ProxyTest) */
    private void maybeAutorun(Intent intent) {
        if (intent != null && intent.getBooleanExtra("autorun", false)) {
            intent.removeExtra("autorun");
            Log.i(TAG, "autorun: uid=" + Process.myUid());
            runAll();
        }
    }

    // ---------------------------------------------------------------- UI helpers

    private TextView label(String s) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(12);
        t.setTextColor(Color.GRAY);
        t.setPadding(0, dp(8), 0, 0);
        return t;
    }

    private EditText input(String def) {
        EditText e = new EditText(this);
        e.setText(def);
        e.setSingleLine(true);
        e.setTextSize(13);
        e.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        return e;
    }

    private Button button(String s, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(s);
        b.setAllCaps(false);
        b.setOnClickListener(l);
        return b;
    }

    private LinearLayout row(View a, View b) {
        LinearLayout r = new LinearLayout(this);
        r.setOrientation(LinearLayout.HORIZONTAL);
        r.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        r.addView(a, lp);
        r.addView(b, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        return r;
    }

    private void refreshInfo() {
        StringBuilder sb = new StringBuilder();
        sb.append("包名   : ").append(getPackageName()).append('\n');
        sb.append("UID    : ").append(Process.myUid()).append("   ← WebUI「生效 UID」应包含它\n");
        String sysProxy = System.getProperty("http.proxyHost");
        sb.append("JVM代理: ").append(sysProxy == null ? "无" : sysProxy + ":" + System.getProperty("http.proxyPort")).append('\n');
        try {
            ConnectivityManager cm = (ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE);
            Network n = cm.getActiveNetwork();
            ProxyInfo pi = cm.getDefaultProxy();
            sb.append("系统代理: ").append(pi == null ? "无" : pi.getHost() + ":" + pi.getPort()).append('\n');
            boolean vpn = false;
            String transport = "无网络";
            if (n != null) {
                NetworkCapabilities nc = cm.getNetworkCapabilities(n);
                if (nc != null) {
                    vpn = nc.hasTransport(NetworkCapabilities.TRANSPORT_VPN);
                    transport = nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ? "Wi-Fi"
                            : nc.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ? "移动数据"
                            : nc.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ? "以太网" : "其他";
                }
                LinkProperties lp = cm.getLinkProperties(n);
                if (lp != null) transport += " (" + lp.getInterfaceName() + ")";
            }
            sb.append("网络   : ").append(transport).append('\n');
            sb.append("VPN    : ").append(vpn ? "是 ⚠" : "否").append('\n');
        } catch (Exception e) {
            sb.append("网络信息读取失败: ").append(e).append('\n');
        }
        sb.append("说明   : 所有 Java 请求都强制 Proxy.NO_PROXY，\n         若上游代理仍收到请求 = 透明代理生效");
        info.setText(sb.toString());
    }

    private void append(String name, boolean ok, long ms, String head, String body) {
        main.post(() -> {
            String time = new SimpleDateFormat("HH:mm:ss", Locale.US).format(new Date());
            StringBuilder sb = new StringBuilder();
            sb.append(ok ? "✔ " : "✘ ").append(name).append("  ").append(ms).append("ms  [").append(time).append("]\n");
            sb.append("  ").append(head).append('\n');
            String ip = findIp(body);
            if (ip != null) sb.append("  出口 IP: ").append(ip).append('\n');
            if (body != null && !body.isEmpty()) {
                String b = body.trim();
                if (b.length() > 400) b = b.substring(0, 400) + " …";
                sb.append("  ").append(b.replace("\n", "\n  ")).append('\n');
            }
            sb.append('\n');
            log.append(sb.toString());
            for (String line : sb.toString().split("\n")) if (!line.isEmpty()) Log.i(TAG, line);
        });
    }

    private static String findIp(String body) {
        if (body == null) return null;
        Matcher m = IPV4.matcher(body);
        return m.find() ? m.group(1) : null;
    }

    // ---------------------------------------------------------------- tests

    private void runAll() {
        pool.execute(() -> {
            for (int i = 1; i <= 4; i++) runTest(i);
            main.post(() -> runWebView(null));
        });
    }

    private void runOne(int id) { pool.execute(() -> runTest(id)); }

    private void runTest(int id) {
        long t0 = System.currentTimeMillis();
        String name = id == 1 ? "1 HttpURLConnection(HTTP)" : id == 2 ? "2 HttpsURLConnection(HTTPS)"
                : id == 3 ? "3 Java Socket(手写HTTP)" : "4 Native C socket(JNI)";
        try {
            String[] r;
            switch (id) {
                case 1: r = urlConnection(text(httpUrl)); break;
                case 2: r = urlConnection(text(httpsUrl)); break;
                case 3: r = javaSocket(text(httpUrl)); break;
                default: r = nativeSocket(text(httpUrl)); break;
            }
            append(name, true, System.currentTimeMillis() - t0, r[0], r[1]);
        } catch (Throwable e) {
            append(name, false, System.currentTimeMillis() - t0, e.getClass().getSimpleName() + ": " + e.getMessage(), "");
        }
    }

    private String text(EditText e) {
        final String[] out = new String[1];
        final Object lock = new Object();
        synchronized (lock) {
            main.post(() -> { synchronized (lock) { out[0] = e.getText().toString().trim(); lock.notifyAll(); } });
            try { while (out[0] == null) lock.wait(); } catch (InterruptedException ignored) { }
        }
        return out[0];
    }

    /** Test 1 / 2: java.net.HttpURLConnection with the system proxy explicitly disabled. */
    private static String[] urlConnection(String url) throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection(Proxy.NO_PROXY);
        c.setConnectTimeout(15000);
        c.setReadTimeout(15000);
        c.setRequestProperty("User-Agent", "proxytest-urlconnection");
        try {
            int code = c.getResponseCode();
            InputStream in = code >= 400 ? c.getErrorStream() : c.getInputStream();
            String body = in == null ? "" : readAll(in, 64 * 1024);
            return new String[]{"HTTP " + code + " " + c.getResponseMessage(), body};
        } finally {
            c.disconnect();
        }
    }

    /** Test 3: plain java.net.Socket, HTTP/1.1 request written by hand. */
    private static String[] javaSocket(String url) throws Exception {
        URL u = new URL(url);
        if (!"http".equals(u.getProtocol())) throw new IllegalArgumentException("Socket 测试只支持 http:// 地址");
        int port = u.getPort() > 0 ? u.getPort() : 80;
        InetAddress[] addrs = InetAddress.getAllByName(u.getHost());
        InetAddress v4 = null;
        for (InetAddress a : addrs) if (a.getAddress().length == 4) { v4 = a; break; }
        if (v4 == null) v4 = addrs[0];
        try (Socket s = new Socket(Proxy.NO_PROXY)) {
            s.connect(new InetSocketAddress(v4, port), 15000);
            s.setSoTimeout(15000);
            String path = u.getFile().isEmpty() ? "/" : u.getFile();
            String req = "GET " + path + " HTTP/1.0\r\nHost: " + u.getHost() + "\r\nUser-Agent: proxytest-socket\r\n"
                    + "Accept: */*\r\nConnection: close\r\n\r\n";
            OutputStream os = s.getOutputStream();
            os.write(req.getBytes(StandardCharsets.US_ASCII));
            os.flush();
            return splitHttp(readAll(s.getInputStream(), 64 * 1024), "连接 " + v4.getHostAddress() + ":" + port);
        }
    }

    /** Test 4: native socket()/connect() in C via JNI. */
    private static String[] nativeSocket(String url) throws Exception {
        URL u = new URL(url);
        if (!"http".equals(u.getProtocol())) throw new IllegalArgumentException("Native 测试只支持 http:// 地址");
        int port = u.getPort() > 0 ? u.getPort() : 80;
        String path = u.getFile().isEmpty() ? "/" : u.getFile();
        String resp = new String(nativeHttpGet(u.getHost(), port, path), StandardCharsets.UTF_8);
        if (resp.startsWith("NATIVE_ERROR")) throw new Exception(resp);
        return splitHttp(resp, "native connect " + u.getHost() + ":" + port);
    }

    /** Test 5: Android WebView (Chromium network stack). */
    private void runWebView(Runnable done) {
        webDone = done;
        webStart = System.currentTimeMillis();
        webView.stopLoading();
        webView.loadUrl(httpsUrl.getText().toString().trim());
    }

    private void finishWeb() {
        Runnable d = webDone;
        webDone = null;
        if (d != null) d.run();
        main.post(() -> scroll.post(() -> scroll.fullScroll(View.FOCUS_DOWN)));
    }

    private static String[] splitHttp(String raw, String prefix) {
        int idx = raw.indexOf("\r\n\r\n");
        String head = idx >= 0 ? raw.substring(0, idx) : raw;
        String body = idx >= 0 ? raw.substring(idx + 4) : "";
        String status = head.split("\r\n", 2)[0];
        return new String[]{prefix + " → " + status, body};
    }

    private static String readAll(InputStream in, int max) throws Exception {
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int n;
        while (bos.size() < max && (n = in.read(buf)) > 0) bos.write(buf, 0, n);
        return new String(bos.toByteArray(), StandardCharsets.UTF_8);
    }

    @Override
    protected void onDestroy() {
        pool.shutdownNow();
        webView.destroy();
        super.onDestroy();
    }
}
