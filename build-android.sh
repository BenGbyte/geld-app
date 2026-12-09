#!/bin/bash
set -e
mkdir -p www && cp index.html www/index.html
npm install
npx cap add android

# Vollbild: Status- und Navigationsleiste ausblenden (Wischen vom Rand zeigt sie kurz)
mkdir -p android/app/src/main/java/de/geld/app
cat > android/app/src/main/java/de/geld/app/MainActivity.java <<'JAVA'
package de.geld.app;

import android.os.Build;
import android.os.Bundle;
import android.view.WindowManager;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import com.getcapacitor.BridgeActivity;

public class MainActivity extends BridgeActivity {
  @Override
  public void onCreate(Bundle savedInstanceState) {
    registerPlugin(AppLockPlugin.class);
    registerPlugin(LiveUpdatePlugin.class);
    registerPlugin(WidgetDataPlugin.class);
    super.onCreate(savedInstanceState);
    if (Build.VERSION.SDK_INT >= 28) {
      getWindow().getAttributes().layoutInDisplayCutoutMode =
          WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
    }
    hideBars();
  }

  @Override
  public void onWindowFocusChanged(boolean hasFocus) {
    super.onWindowFocusChanged(hasFocus);
    if (hasFocus) hideBars();
  }

  private void hideBars() {
    WindowInsetsControllerCompat c =
        WindowCompat.getInsetsController(getWindow(), getWindow().getDecorView());
    c.setSystemBarsBehavior(WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
    c.hide(WindowInsetsCompat.Type.systemBars());
  }
}
JAVA

# App-Sperre: kleines eigenes Plugin, das die Displaysperre des Handys abfragt (Fingerabdruck, Gesicht, PIN, Muster)
cat > android/app/src/main/java/de/geld/app/AppLockPlugin.java <<'JAVA'
package de.geld.app;

import androidx.biometric.BiometricManager;
import androidx.biometric.BiometricPrompt;
import androidx.core.content.ContextCompat;
import androidx.fragment.app.FragmentActivity;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

@CapacitorPlugin(name = "AppLock")
public class AppLockPlugin extends Plugin {
  private static final int AUTH =
      BiometricManager.Authenticators.BIOMETRIC_WEAK | BiometricManager.Authenticators.DEVICE_CREDENTIAL;

  @PluginMethod
  public void available(PluginCall call) {
    int r = BiometricManager.from(getContext()).canAuthenticate(AUTH);
    JSObject o = new JSObject();
    o.put("available", r == BiometricManager.BIOMETRIC_SUCCESS);
    o.put("code", r);
    call.resolve(o);
  }

  @PluginMethod
  public void authenticate(PluginCall call) {
    final String title = call.getString("title", "Geld entsperren");
    getActivity().runOnUiThread(() -> {
      try {
        BiometricPrompt p = new BiometricPrompt(
            (FragmentActivity) getActivity(),
            ContextCompat.getMainExecutor(getContext()),
            new BiometricPrompt.AuthenticationCallback() {
              @Override
              public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult result) {
                call.resolve();
              }
              @Override
              public void onAuthenticationError(int code, CharSequence msg) {
                call.reject(String.valueOf(msg), String.valueOf(code));
              }
            });
        p.authenticate(new BiometricPrompt.PromptInfo.Builder()
            .setTitle(title)
            .setSubtitle("Fingerabdruck, Gesicht oder Displaysperre")
            .setAllowedAuthenticators(AUTH)
            .build());
      } catch (Exception e) {
        call.reject(String.valueOf(e.getMessage()));
      }
    });
  }
}
JAVA
printf '\ndependencies {\n    implementation "androidx.biometric:biometric:1.1.0"\n}\n' >> android/app/build.gradle

# Live-Update: neue index.html von GitHub Pages laden und ohne neue APK verwenden.
# Startet eine neue Version nicht sauber (kein ok() vom JavaScript), wird beim nächsten Start automatisch die eingebaute Version genommen.
cat > android/app/src/main/java/de/geld/app/LiveUpdatePlugin.java <<'JAVA'
package de.geld.app;

import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;

@CapacitorPlugin(name = "LiveUpdate")
public class LiveUpdatePlugin extends Plugin {
  // Version des Android-Teils. Muss zu NATV in der index.html passen.
  static final int NAT = 14;

  private SharedPreferences up() { return getContext().getSharedPreferences("geld_update", Context.MODE_PRIVATE); }
  private SharedPreferences cap() {
    return getContext().getSharedPreferences(com.getcapacitor.plugin.WebView.WEBVIEW_PREFS_NAME, Context.MODE_PRIVATE);
  }

  @Override
  public void load() {
    try { del(new File(getContext().getCacheDir(), "upd")); } catch (Exception ignored) {}
    if (up().getBoolean("pending", false)) {
      up().edit().putBoolean("pending", false).putInt("v", 0).commit();
      cap().edit().putString(com.getcapacitor.plugin.WebView.CAP_SERVER_PATH, "").commit();
      try { getBridge().setServerAssetPath("public"); } catch (Exception ignored) {}
    }
  }

  private static void del(File f) {
    File[] c = f.listFiles();
    if (c != null) for (File x : c) del(x);
    f.delete();
  }

  @PluginMethod
  public void info(PluginCall call) {
    JSObject o = new JSObject();
    o.put("nat", NAT);
    o.put("live", up().getInt("v", 0));
    call.resolve(o);
  }

  @PluginMethod
  public void ok(PluginCall call) {
    up().edit().putBoolean("pending", false).apply();
    String curPath = cap().getString(com.getcapacitor.plugin.WebView.CAP_SERVER_PATH, "");
    File[] fs = new File(getContext().getFilesDir(), "live").listFiles();
    if (fs != null) for (File f : fs) if (curPath == null || !f.getAbsolutePath().equals(curPath)) del(f);
    call.resolve();
  }

  @PluginMethod
  public void get(PluginCall call) {
    final String url = call.getString("url");
    new Thread(() -> {
      try {
        HttpURLConnection h = (HttpURLConnection) new URL(url).openConnection();
        h.setConnectTimeout(10000);
        h.setReadTimeout(30000);
        h.setUseCaches(false);
        h.setRequestProperty("Cache-Control", "no-cache");
        int code = h.getResponseCode();
        if (code != 200) { call.reject("HTTP " + code); return; }
        InputStream in = h.getInputStream();
        ByteArrayOutputStream b = new ByteArrayOutputStream();
        byte[] buf = new byte[16384];
        int n;
        while ((n = in.read(buf)) > 0) b.write(buf, 0, n);
        in.close();
        JSObject o = new JSObject();
        o.put("data", b.toString("UTF-8"));
        call.resolve(o);
      } catch (Exception e) {
        call.reject(String.valueOf(e.getMessage()));
      }
    }).start();
  }

  @PluginMethod
  public void install(PluginCall call) {
    String html = call.getString("html");
    Integer v = call.getInt("v", 0);
    if (html == null || !html.contains("const APPV=") || !html.contains("</html>")) { call.reject("invalid"); return; }
    try {
      final File d = new File(new File(getContext().getFilesDir(), "live"), "v" + v);
      d.mkdirs();
      FileOutputStream o = new FileOutputStream(new File(d, "index.html"));
      o.write(html.getBytes("UTF-8"));
      o.close();
      up().edit().putBoolean("pending", true).putInt("v", v).commit();
      cap().edit().putString(com.getcapacitor.plugin.WebView.CAP_SERVER_PATH, d.getAbsolutePath()).commit();
      call.resolve();
      getBridge().executeOnMainThread(() -> getBridge().setServerBasePath(d.getAbsolutePath()));
    } catch (Exception e) {
      call.reject(String.valueOf(e.getMessage()));
    }
  }

  @PluginMethod
  public void reset(PluginCall call) {
    up().edit().putBoolean("pending", false).putInt("v", 0).commit();
    cap().edit().putString(com.getcapacitor.plugin.WebView.CAP_SERVER_PATH, "").commit();
    call.resolve();
    getBridge().executeOnMainThread(() -> getBridge().setServerAssetPath("public"));
  }

  // ---- APK-Update direkt in der App: laden, prüfen, Android-Installationsdialog öffnen ----
  private File apkFile() { return new File(new File(getContext().getCacheDir(), "upd"), "geld-app.apk"); }

  private static long vcode(PackageInfo p) {
    return Build.VERSION.SDK_INT >= 28 ? p.getLongVersionCode() : p.versionCode;
  }

  @PluginMethod
  public void apk(PluginCall call) {
    final String url = call.getString("url");
    new Thread(() -> {
      try {
        File f = apkFile();
        f.getParentFile().mkdirs();
        HttpURLConnection h = (HttpURLConnection) new URL(url).openConnection();
        h.setInstanceFollowRedirects(true);
        h.setConnectTimeout(15000);
        h.setReadTimeout(60000);
        h.setUseCaches(false);
        int code = h.getResponseCode();
        if (code != 200) { call.reject("HTTP " + code); return; }
        long len = h.getContentLength();
        InputStream in = h.getInputStream();
        FileOutputStream out = new FileOutputStream(f);
        byte[] buf = new byte[65536];
        long done = 0; int n, last = -1;
        while ((n = in.read(buf)) > 0) {
          out.write(buf, 0, n);
          done += n;
          if (len > 0) {
            int p = (int) (done * 100 / len);
            if (p != last) { last = p; JSObject e = new JSObject(); e.put("p", p); notifyListeners("apkProgress", e); }
          }
        }
        out.close(); in.close();
        PackageManager pm = getContext().getPackageManager();
        PackageInfo neu = pm.getPackageArchiveInfo(f.getAbsolutePath(), 0);
        PackageInfo alt = pm.getPackageInfo(getContext().getPackageName(), 0);
        if (neu == null || !getContext().getPackageName().equals(neu.packageName)) { f.delete(); call.reject("invalid"); return; }
        if (vcode(neu) <= vcode(alt)) { f.delete(); call.reject("notnewer"); return; }
        startInstall(call);
      } catch (Exception e) {
        call.reject(String.valueOf(e.getMessage()));
      }
    }).start();
  }

  @PluginMethod
  public void apkInstall(PluginCall call) {
    if (!apkFile().exists()) { call.reject("nofile"); return; }
    startInstall(call);
  }

  private void startInstall(PluginCall call) {
    Context ctx = getContext();
    JSObject o = new JSObject();
    if (Build.VERSION.SDK_INT >= 26 && !ctx.getPackageManager().canRequestPackageInstalls()) {
      Intent s = new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + ctx.getPackageName()));
      s.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
      ctx.startActivity(s);
      o.put("state", "perm");
      call.resolve(o);
      return;
    }
    Uri u = ApkProvider.getUriForFile(ctx, ctx.getPackageName() + ".geldapk", apkFile());
    Intent i = new Intent(Intent.ACTION_VIEW);
    i.setDataAndType(u, "application/vnd.android.package-archive");
    i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
    ctx.startActivity(i);
    o.put("state", "started");
    call.resolve(o);
  }

  @PluginMethod
  public void open(PluginCall call) {
    try {
      Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse(call.getString("url")));
      i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
      getContext().startActivity(i);
      call.resolve();
    } catch (Exception e) {
      call.reject(String.valueOf(e.getMessage()));
    }
  }
}
JAVA

# App-Symbol: Euro statt Capacitor-Standardsymbol (Dateien icon-*.png liegen neben diesem Skript)
if [ -f icon-fg.png ] && [ -f icon-bg.png ] && [ -f icon-legacy.png ]; then
  R=android/app/src/main/res
  find "$R" -name 'ic_launcher.png' -delete
  find "$R" -name 'ic_launcher_round.png' -delete
  mkdir -p "$R/mipmap-xxxhdpi" "$R/mipmap-anydpi-v26"
  cp icon-fg.png "$R/mipmap-xxxhdpi/ic_geld_fg.png"
  cp icon-bg.png "$R/mipmap-xxxhdpi/ic_geld_bg.png"
  cp icon-legacy.png "$R/mipmap-xxxhdpi/ic_launcher.png"
  cp icon-legacy.png "$R/mipmap-xxxhdpi/ic_launcher_round.png"
  cat > "$R/mipmap-anydpi-v26/ic_launcher.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_geld_bg"/>
    <foreground android:drawable="@mipmap/ic_geld_fg"/>
</adaptive-icon>
XML
  cp "$R/mipmap-anydpi-v26/ic_launcher.xml" "$R/mipmap-anydpi-v26/ic_launcher_round.xml"
fi

# Eigener FileProvider nur für die heruntergeladene Update-APK (keine Kollision mit Capacitors Provider)
cat > android/app/src/main/java/de/geld/app/ApkProvider.java <<'JAVA'
package de.geld.app;

public class ApkProvider extends androidx.core.content.FileProvider {}
JAVA
mkdir -p android/app/src/main/res/xml
cat > android/app/src/main/res/xml/geld_apk_paths.xml <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<paths>
    <cache-path name="upd" path="upd/" />
</paths>
XML

# Widget (Android): frei skalierbar ab 1x1. Inhalt/Reihenfolge/Größe kommen aus der App (WidgetData.set).
# Nur von Android erlaubte Widget-Bausteine verwenden (FrameLayout, LinearLayout, TextView) – sonst "Widget kann nicht hinzugefügt werden".
cat > android/app/src/main/java/de/geld/app/WidgetDataPlugin.java <<'JAVA'
package de.geld.app;

import android.appwidget.AppWidgetManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import org.json.JSONArray;
import org.json.JSONObject;

@CapacitorPlugin(name = "WidgetData")
public class WidgetDataPlugin extends Plugin {
  @PluginMethod
  public void set(PluginCall call) {
    SharedPreferences p = getContext().getSharedPreferences("geldwidget", Context.MODE_PRIVATE);
    p.edit()
        .putString("items", call.getString("items", "[]"))
        .putString("bg", call.getString("bg", "g"))
        .putString("per", call.getString("per", "{}"))
        .putString("va", call.getString("va", "c"))
        .putInt("yo", call.getInt("yo", 0))
        .putBoolean("ol", Boolean.TRUE.equals(call.getBoolean("ol", false)))
        .putString("tm", call.getString("tm", "a"))
        .putString("pet", call.getString("pet", ""))
        .putString("ks", call.getString("ks", "std"))
        .apply();
    GeldWidget.updateAll(getContext());
    call.resolve(new JSObject());
  }

  @PluginMethod
  public void sizes(PluginCall call) {
    JSObject o = new JSObject();
    try {
      AppWidgetManager m = AppWidgetManager.getInstance(getContext());
      JSONArray a = new JSONArray();
      for (Class<?> k : GeldWidgets.ALL) for (int id : m.getAppWidgetIds(new ComponentName(getContext(), k))) {
        int[] d = GeldWidget.dims(m, id, null);
        JSONObject x = new JSONObject();
        x.put("id", id);
        x.put("w", d[0]);
        x.put("h", d[1]);
        a.put(x);
      }
      o.put("list", a);
    } catch (Exception e) {
      o.put("list", new JSONArray());
    }
    call.resolve(o);
  }

  @PluginMethod
  public void pin(PluginCall call) {
    JSObject o = new JSObject();
    boolean ok = false;
    try {
      AppWidgetManager m = AppWidgetManager.getInstance(getContext());
      Class<?> k = GeldWidget.class;
      Integer c = call.getInt("c", 0), r = call.getInt("r", 0);
      if (c != null && r != null && c > 0 && r > 0) {
        try { k = Class.forName("de.geld.app.GW" + c + r); } catch (Exception ignored) {}
      }
      if (Build.VERSION.SDK_INT >= 26 && m.isRequestPinAppWidgetSupported()) {
        ok = m.requestPinAppWidget(new ComponentName(getContext(), k), null, null);
      }
    } catch (Exception ignored) {}
    o.put("ok", ok);
    call.resolve(o);
  }
}
JAVA

cat > android/app/src/main/java/de/geld/app/GeldWidget.java <<'JAVA'
package de.geld.app;

import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RadialGradient;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.os.Build;
import android.os.Bundle;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.widget.RemoteViews;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import org.json.JSONArray;
import org.json.JSONObject;

public class GeldWidget extends AppWidgetProvider {
  // Platzbedarf in dp – identisch mit wgFit() in der index.html
  static final int[] VH = {34, 42, 54};
  static final int[] HW = {56, 72, 96};
  static final int[][] IT = {
      {R.layout.widget_it_v_s, R.layout.widget_it_v_m, R.layout.widget_it_v_l},
      {R.layout.widget_it_h_s, R.layout.widget_it_h_m, R.layout.widget_it_h_l}};
  // Blasen: Höhe untereinander / Breite und Höhe nebeneinander (dp)
  static final int[] BVH = {70, 100, 140, 200};
  static final int[] PV = {44, 60, 80};
  static final int[] BHW = {150, 190, 240, 300};
  static final int[] BHN = {58, 90, 130, 180};
  static final int[][] BL = {
      {R.layout.widget_bub_v_s, R.layout.widget_bub_v_m, R.layout.widget_bub_v_l, R.layout.widget_bub_v_x},
      {R.layout.widget_bub_h_s, R.layout.widget_bub_h_m, R.layout.widget_bub_h_l, R.layout.widget_bub_h_x}};
  static final int[][] BP = {
      {R.layout.widget_bubp_v_s, R.layout.widget_bubp_v_m, R.layout.widget_bubp_v_l, R.layout.widget_bubp_v_x},
      {R.layout.widget_bubp_h_s, R.layout.widget_bubp_h_m, R.layout.widget_bubp_h_l, R.layout.widget_bubp_h_x}};

  static void updateAll(Context ctx) {
    AppWidgetManager m = AppWidgetManager.getInstance(ctx);
    for (Class<?> k : GeldWidgets.ALL)
      for (int id : m.getAppWidgetIds(new ComponentName(ctx, k))) render(ctx, m, id, null);
  }

  @Override
  public void onUpdate(Context ctx, AppWidgetManager m, int[] ids) {
    for (int id : ids) render(ctx, m, id, null);
  }

  @Override
  public void onAppWidgetOptionsChanged(Context ctx, AppWidgetManager m, int id, Bundle opts) {
    render(ctx, m, id, opts);
  }

  // Hochformat: Breite = MIN_WIDTH, Höhe = MAX_HEIGHT (so meldet Android die echte Größe)
  static int[] dims(AppWidgetManager m, int id, Bundle opts) {
    if (opts == null) opts = m.getAppWidgetOptions(id);
    int w = opts == null ? 0 : opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH);
    int h = opts == null ? 0 : opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT);
    if (w <= 0) w = 170;
    if (h <= 0) h = 80;
    return new int[] {w, h};
  }

  static int sz(String s) { return "x".equals(s) ? 3 : "l".equals(s) ? 2 : "m".equals(s) ? 1 : 0; }

  // Platzbedarf {Hauptrichtung, Höhe bei nebeneinander} – identisch mit wNeed() in der index.html
  static int[] need(JSONObject it, boolean hz) {
    if (it.optBoolean("b", false)) return hz ? new int[] {56, 32} : new int[] {36, 0};
    int z = sz(it.optString("sz", "s"));
    if (it.optBoolean("x", false)) return hz ? new int[] {BHW[z], BHN[z]} : new int[] {BVH[z], 0};
    z = Math.min(z, 2);
    if (it.optBoolean("p", false)) return hz ? new int[] {PV[z], PV[z]} : new int[] {PV[z], 0};
    return hz ? new int[] {HW[z], VH[z]} : new int[] {VH[z], 0};
  }

  // Größte Blase in der Mitte, die anderen zwei links/rechts eng daneben und etwas höher; dann auf die Fläche skaliert.
  // Ergebnis: {cx, cy, r} je Blase (Index 0 Einnahmen, 1 Ausgaben, 2 Zurückgelegt) und ord = {links, Mitte, rechts}
  // Anordnung md: v = versetzt (Mitte tiefer), t/c/b = in einer Reihe oben/mittig/unten, p = Dreieck (größte unten, zwei darüber)
  // Größte Blase in der Mitte (bzw. unten), die anderen eng daneben; dann auf die Fläche skaliert. Gleich wie bubGeo() in der index.html.
  static float[][] bubLay(int wdp, int hdp, double[] n, int[] ord, String md) {
    double mx = Math.max(Math.max(n[0], n[1]), Math.max(n[2], 0));
    if (mx <= 0) mx = 1;
    float[] u = new float[3];
    for (int i = 0; i < 3; i++) u[i] = (float) Math.max(0.55, Math.sqrt(Math.max(0, n[i]) / mx));
    int c = 0;
    for (int i = 1; i < 3; i++) if (u[i] > u[c]) c = i;
    int l = c == 0 ? 1 : 0, r = c == 2 ? 1 : 2;
    ord[0] = l; ord[1] = c; ord[2] = r;
    float[] x = new float[3], y = new float[3];
    float g = 0.06f;
    for (int k = 0; k < 2; k++) {
      int i = k == 0 ? l : r;
      float d = u[c] + u[i] + g, dy;
      if ("p".equals(md)) {
        x[i] = (k == 0 ? -1 : 1) * (u[i] + g / 2);
        y[i] = -(float) Math.sqrt(Math.max(0, d * d - x[i] * x[i]));
        continue;
      }
      if ("t".equals(md)) dy = u[i] - u[c];
      else if ("b".equals(md)) dy = u[c] - u[i];
      else if ("c".equals(md)) dy = 0;
      else dy = -Math.max((u[c] - u[i]) * 0.6f, 0.35f * u[i]);
      x[i] = (k == 0 ? -1 : 1) * (float) Math.sqrt(Math.max(0, d * d - dy * dy));
      y[i] = dy;
    }
    float x0 = 1e9f, x1 = -1e9f, y0 = 1e9f, y1 = -1e9f;
    for (int i = 0; i < 3; i++) {
      x0 = Math.min(x0, x[i] - u[i]); x1 = Math.max(x1, x[i] + u[i]);
      y0 = Math.min(y0, y[i] - u[i]); y1 = Math.max(y1, y[i] + u[i]);
    }
    float sc = Math.min((wdp - 4) / (x1 - x0), (hdp - 4) / (y1 - y0));
    float[][] o = new float[3][3];
    for (int i = 0; i < 3; i++) {
      o[i][0] = wdp / 2f + (x[i] - (x0 + x1) / 2) * sc;
      o[i][1] = "t".equals(md) ? 2 + (y[i] - y0) * sc : "b".equals(md) ? hdp - 2 - (y1 - y[i]) * sc : hdp / 2f + (y[i] - (y0 + y1) / 2) * sc;
      o[i][2] = u[i] * sc;
    }
    return o;
  }

  // Schrift mit Kontur: dieselbe Vorlage mit Schatten-Umrandung (…_o), sonst die normale
  // Darstellung: tm "d" (weiße Schrift) / "l" (dunkle Schrift) / "a" (folgt dem System); ol = Schrift mit Kontur
  static int lay(Context ctx, int id, boolean ol, String tm) {
    String sfx = ("d".equals(tm) || "l".equals(tm) ? "_" + tm : "") + (ol ? "_o" : "");
    if (sfx.isEmpty()) return id;
    try {
      int r = ctx.getResources().getIdentifier(ctx.getResources().getResourceEntryName(id) + sfx, "layout", ctx.getPackageName());
      return r != 0 ? r : id;
    } catch (Exception e) { return id; }
  }

  static Bitmap petBmp(Context ctx, String b64, int dp) {
    if (b64 == null || b64.isEmpty()) return null;
    try {
      byte[] raw = android.util.Base64.decode(b64, android.util.Base64.DEFAULT);
      Bitmap src = BitmapFactory.decodeByteArray(raw, 0, raw.length);
      if (src == null) return null;
      int px = Math.round(dp * ctx.getResources().getDisplayMetrics().density);
      return Bitmap.createScaledBitmap(src, px, px, true);
    } catch (Exception e) { return null; }
  }

  static Bitmap bubBmp(Context ctx, int wdp, int hdp, double[] n, String[] t, boolean glass, String md, boolean ol) {
    float d = Math.min(ctx.getResources().getDisplayMetrics().density, 2.5f);
    int W = Math.max(1, Math.round(wdp * d)), H = Math.max(1, Math.round(hdp * d));
    Bitmap bm = Bitmap.createBitmap(W, H, Bitmap.Config.ARGB_8888);
    Canvas c = new Canvas(bm);
    int[] ord = new int[3];
    float[][] L = bubLay(wdp, hdp, n, ord, md);
    int[] col = {0xFF2FB45A, 0xFFFF5B5B, 0xFF9B6BFF};
    String[] lab = {"Einnahmen", "Ausgaben", "Zur\u00fcckgelegt"};
    Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
    Paint q = new Paint(Paint.ANTI_ALIAS_FLAG);
    if (ol) q.setShadowLayer(1.6f * d, 0, 0, 0x99000000);
    int[] draw = {ord[0], ord[2], ord[1]};
    for (int i : draw) {
      float X = L[i][0] * d, Y = L[i][1] * d, R0 = L[i][2] * d;
      p.setShader(null);
      p.setStyle(Paint.Style.FILL);
      p.setColor(glass ? ((col[i] & 0x00FFFFFF) | 0x8C000000) : col[i]);
      c.drawCircle(X, Y, R0, p);
      if (glass) {
        p.setShader(new RadialGradient(X - R0 * 0.4f, Y - R0 * 0.5f, R0 * 1.1f, 0x8CFFFFFF, 0x00FFFFFF, Shader.TileMode.CLAMP));
        c.drawCircle(X, Y, R0, p);
        p.setShader(null);
        p.setStyle(Paint.Style.STROKE);
        p.setStrokeWidth(1.2f * d);
        p.setColor(0x8CFFFFFF);
        c.drawCircle(X, Y, R0 - 0.6f * d, p);
        p.setStyle(Paint.Style.FILL);
      }
      p.setColor(0xFFFFFFFF);
      if (ol) p.setShadowLayer(1.6f * d, 0, 0, 0x99000000);
      p.setTextAlign(Paint.Align.CENTER);
      p.setTypeface(Typeface.DEFAULT_BOLD);
      float fv = R0 * 0.42f;
      p.setTextSize(fv);
      float tw = p.measureText(t[i]);
      if (tw > R0 * 1.7f) { fv = fv * R0 * 1.7f / tw; p.setTextSize(fv); }
      if (L[i][2] >= 22) {
        q.setColor(0xD9FFFFFF);
        q.setTextAlign(Paint.Align.CENTER);
        float fl = R0 * 0.22f;
        q.setTextSize(fl);
        float lw = q.measureText(lab[i]);
        if (lw > R0 * 1.6f) { fl = fl * R0 * 1.6f / lw; q.setTextSize(fl); }
        c.drawText(lab[i], X, Y - fv * 0.45f, q);
        c.drawText(t[i], X, Y + fv * 0.55f, p);
      } else {
        c.drawText(t[i], X, Y + fv * 0.35f, p);
      }
      p.clearShadowLayer();
    }
    return bm;
  }

  static int fitCount(JSONArray a, int w, int h) {
    boolean hz = h < 120;
    int gap = hz ? 6 : 4, aw = w - 20, ah = h - 20, used = 0, cnt = 0;
    for (int i = 0; i < a.length(); i++) {
      JSONObject it = a.optJSONObject(i);
      if (it == null) continue;
      int[] nd = need(it, hz);
      if (hz && nd[1] > ah) continue;
      int add = nd[0] + (cnt > 0 ? gap : 0);
      if (used + add > (hz ? aw : ah)) continue;
      used += add;
      cnt++;
    }
    return cnt;
  }

  static int grav(String al) {
    int h = "c".equals(al) ? Gravity.CENTER_HORIZONTAL : "r".equals(al) ? Gravity.END : Gravity.START;
    return h | Gravity.CENTER_VERTICAL;
  }

  static void render(Context ctx, AppWidgetManager m, int id, Bundle opts) {
    SharedPreferences p = ctx.getSharedPreferences("geldwidget", Context.MODE_PRIVATE);
    String pkg = ctx.getPackageName();
    int[] d = dims(m, id, opts);
    int w = d[0], h = d[1];
    String td = new SimpleDateFormat("yyyy-MM-dd", Locale.GERMANY).format(new Date());
    String items = p.getString("items", "[]"), bg = p.getString("bg", "g"), va = "c";
    int yo = p.getInt("yo", 0);
    boolean ol = p.getBoolean("ol", false);
    String tm = p.getString("tm", "a");
    String ks = p.getString("ks", "std");
    try {
      JSONObject c = new JSONObject(p.getString("per", "{}")).optJSONObject(String.valueOf(id));
      if (c != null) { items = c.optString("items", items); bg = c.optString("bg", bg); yo = c.optInt("yo", yo); ol = c.optBoolean("ol", ol); tm = c.optString("tm", tm); ks = c.optString("ks", ks); }
    } catch (Exception ignored) {}
    JSONArray a;
    try { a = new JSONArray(items); } catch (Exception e) { a = new JSONArray(); }
    // Sichtbarer Kasten: standardmäßig 6 dp höher als die Fläche des Startbildschirms, per Schieberegler ±20 dp.
    // Nur so weit, wie dabei kein Element verloren geht.
    // Schieberegler yo: Abstand zum Standard (6 dp höher) in dp, begrenzt auf den Bereich, in dem alle Elemente sichtbar bleiben – gleich wie wgOffY() in der index.html
    float off = 0;
    if (Build.VERSION.SDK_INT >= 31) {
      int n0 = fitCount(a, w, h), lo = 0, hi = 0;
      for (int o = -24; o < 0; o++) if (fitCount(a, w, h + o) >= n0) { lo = o; break; }
      for (int o = 24; o > 0; o--) if (fitCount(a, w, h - o) >= n0) { hi = o; break; }
      int df = Math.max(lo, Math.min(hi, -6));
      // yo: -100 … 100, Mitte (0) = Standard; links bis ganz hoch, rechts bis ganz tief – gleich wie wgMap() in der index.html
      float s = Math.max(-100, Math.min(100, yo)) / 100f;
      off = s < 0 ? df + s * (df - lo) : df + s * (hi - df);
    }

    RemoteViews v = new RemoteViews(pkg, lay(ctx, R.layout.widget_geld, ol, tm));
    if (off != 0) {
      try {
        v.setViewLayoutMargin(R.id.w_box, RemoteViews.MARGIN_TOP, Math.max(0f, off), TypedValue.COMPLEX_UNIT_DIP);
        v.setViewLayoutMargin(R.id.w_box, RemoteViews.MARGIN_BOTTOM, Math.max(0f, -off), TypedValue.COMPLEX_UNIT_DIP);
        h -= (int) Math.ceil(Math.abs(off));
      } catch (Throwable ignored) {}
    }
    v.setInt(R.id.w_box, "setBackgroundResource",
        "c".equals(bg) ? R.drawable.widget_bg_clear
        : "s".equals(bg) ? ("d".equals(tm) ? R.drawable.widget_bg_solid_d : "l".equals(tm) ? R.drawable.widget_bg_solid_l : R.drawable.widget_bg_solid)
        : ("d".equals(tm) ? R.drawable.widget_bg_d : "l".equals(tm) ? R.drawable.widget_bg_l : R.drawable.widget_bg));
    // Android wendet Updates auf die vorhandene Ansicht an: vorher leeren, sonst werden Elemente doppelt angehängt
    v.removeAllViews(R.id.w_h);
    v.removeAllViews(R.id.w_v);

    boolean hz = h < 120;
    int gap = hz ? 6 : 4, aw = w - 20, ah = h - 20, used = 0, cnt = 0;
    int cont = hz ? R.id.w_h : R.id.w_v;
    v.setViewVisibility(R.id.w_h, hz ? View.VISIBLE : View.GONE);
    v.setViewVisibility(R.id.w_v, hz ? View.GONE : View.VISIBLE);
    int vg = "t".equals(va) ? Gravity.TOP : "b".equals(va) ? Gravity.BOTTOM : Gravity.CENTER_VERTICAL;
    v.setInt(R.id.w_v, "setGravity", vg);
    v.setInt(R.id.w_h, "setGravity", vg);

    for (int i = 0; i < a.length(); i++) {
      JSONObject it = a.optJSONObject(i);
      if (it == null) continue;
      int[] nd = need(it, hz);
      if (hz && nd[1] > ah) continue;
      int add = nd[0] + (cnt > 0 ? gap : 0);
      if (used + add > (hz ? aw : ah)) continue;
      used += add;
      cnt++;
      String u = it.optString("u", "");
      boolean stale = u.length() > 0 && td.compareTo(u) > 0;
      if (it.optBoolean("b", false)) {
        String bt = it.optString("bt", "e");
        int dr = "i".equals(bt) ? R.drawable.widget_btn_i : "l".equals(bt) ? R.drawable.widget_btn_l : "s".equals(bt) ? R.drawable.widget_btn_s : R.drawable.widget_btn;
        int rc = "i".equals(bt) ? 2 : "l".equals(bt) ? 3 : "s".equals(bt) ? 4 : 1;
        RemoteViews b = new RemoteViews(pkg, lay(ctx, hz ? R.layout.widget_bt_h : R.layout.widget_bt_v, ol, tm));
        b.setTextViewText(R.id.wb, it.optString("l", "+"));
        // v43: Knopf-Design aus dem Bonusprogramm (Hintergrund + Schriftfarbe, hell/dunkel passend zur Darstellung)
        if (ks != null && !ks.isEmpty() && !"std".equals(ks)) {
          String sk = "d".equals(tm) ? "_d" : "l".equals(tm) ? "_l" : "";
          int kd = ctx.getResources().getIdentifier("widget_ks_" + ks + sk, "drawable", pkg);
          int kc = ctx.getResources().getIdentifier("wks_" + ks + sk, "color", pkg);
          if (kd != 0 && kc != 0) {
            dr = kd;
            try {
              if (Build.VERSION.SDK_INT >= 31) b.setColorStateList(R.id.wb, "setTextColor", kc);
              else b.setTextColor(R.id.wb, ctx.getColor(kc));
            } catch (Throwable ignored) {}
          }
        }
        b.setInt(R.id.wb, "setBackgroundResource", dr);
        Intent ai = new Intent(ctx, MainActivity.class);
        ai.setAction(Intent.ACTION_VIEW);
        ai.setData(Uri.parse("geld://add?t=" + bt));
        ai.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        b.setOnClickPendingIntent(R.id.wb, PendingIntent.getActivity(ctx, id * 20 + rc, ai,
            PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        v.addView(cont, b);
      } else if (it.optBoolean("x", false)) {
        int z = sz(it.optString("sz", "s"));
        String md = it.optString("ba", "v");
        boolean pyr = "p".equals(md);
        RemoteViews b = new RemoteViews(pkg, (pyr ? BP : BL)[hz ? 1 : 0][z]);
        double[] n = stale ? new double[] {0, 0, 0} : new double[] {it.optDouble("n1", 0), it.optDouble("n2", 0), it.optDouble("n3", 0)};
        String zz = it.optString("z", "");
        String[] tx = {stale ? zz : it.optString("v1", ""), stale ? zz : it.optString("v2", ""), stale ? zz : it.optString("v3", "")};
        int bw = hz ? BHW[z] : aw, bh = hz ? BHN[z] : BVH[z];
        b.setImageViewBitmap(R.id.bimg, bubBmp(ctx, bw, bh, n, tx, it.optBoolean("gl", false), md, ol));
        String[] g = {"inc", "fx", "sp"};
        int[] zid = {R.id.bz1, R.id.bz2, R.id.bz3};
        int[] ord = new int[3];
        float[][] L = bubLay(bw, bh, n, ord, md);
        if (!hz && Build.VERSION.SDK_INT >= 31) {
          try {
            if (pyr) {
              float sy = L[ord[1]][1] - L[ord[1]][2] * 0.35f;
              float sx = (L[ord[0]][0] + L[ord[0]][2] + L[ord[2]][0] - L[ord[2]][2]) / 2;
              b.setViewLayoutHeight(R.id.bzt, sy, TypedValue.COMPLEX_UNIT_DIP);
              b.setViewLayoutHeight(R.id.bz2, bh - sy, TypedValue.COMPLEX_UNIT_DIP);
              b.setViewLayoutWidth(R.id.bz1, sx, TypedValue.COMPLEX_UNIT_DIP);
              b.setViewLayoutWidth(R.id.bz3, bw - sx, TypedValue.COMPLEX_UNIT_DIP);
            } else {
              float s1 = (L[ord[0]][0] + L[ord[0]][2] + L[ord[1]][0] - L[ord[1]][2]) / 2;
              float s2 = (L[ord[1]][0] + L[ord[1]][2] + L[ord[2]][0] - L[ord[2]][2]) / 2;
              b.setViewLayoutWidth(R.id.bz1, s1, TypedValue.COMPLEX_UNIT_DIP);
              b.setViewLayoutWidth(R.id.bz2, s2 - s1, TypedValue.COMPLEX_UNIT_DIP);
              b.setViewLayoutWidth(R.id.bz3, bw - s2, TypedValue.COMPLEX_UNIT_DIP);
            }
          } catch (Throwable ignored) {}
        }
        for (int k = 0; k < 3; k++) {
          Intent gi = new Intent(ctx, MainActivity.class);
          gi.setAction(Intent.ACTION_VIEW);
          gi.setData(Uri.parse("geld://grp?g=" + g[ord[k]]));
          gi.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
          b.setOnClickPendingIntent(zid[k], PendingIntent.getActivity(ctx, id * 20 + 5 + k, gi,
              PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        }
        v.addView(cont, b);
      } else if (it.optBoolean("p", false)) {
        // Tierchen aus dem Bonusprogramm: Bild kommt fertig gezeichnet aus der App
        Bitmap pb = petBmp(ctx, p.getString("pet", ""), PV[Math.min(2, sz(it.optString("sz", "m")))]);
        if (pb == null) continue;
        RemoteViews t = new RemoteViews(pkg, hz ? R.layout.widget_pet_h : R.layout.widget_pet_v);
        t.setImageViewBitmap(R.id.wpi, pb);
        t.setInt(R.id.wpw, "setGravity", grav(it.optString("al", "c")));
        Intent pi = new Intent(ctx, MainActivity.class);
        pi.setAction(Intent.ACTION_VIEW);
        pi.setData(Uri.parse("geld://pet"));
        pi.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        t.setOnClickPendingIntent(R.id.wpw, PendingIntent.getActivity(ctx, id * 20 + 14, pi,
            PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        v.addView(cont, t);
      } else {
        RemoteViews t = new RemoteViews(pkg, lay(ctx, IT[hz ? 1 : 0][Math.min(2, sz(it.optString("sz", "s")))], ol, tm));
        boolean ln = "lent".equals(it.optString("k", ""));
        Intent ti = new Intent(ctx, MainActivity.class);
        ti.setAction(Intent.ACTION_VIEW);
        ti.setData(Uri.parse(ln ? "geld://lent" : "geld://add?t=e"));
        ti.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        t.setOnClickPendingIntent(R.id.wi, PendingIntent.getActivity(ctx, id * 20 + (ln ? 9 : 8), ti,
            PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        int g = grav(it.optString("al", "l"));
        t.setInt(R.id.wl, "setGravity", g);
        t.setInt(R.id.wv, "setGravity", g);
        t.setTextViewText(R.id.wl, it.optString("l", ""));
        t.setTextViewText(R.id.wv, stale ? it.optString("z", "") : it.optString("v", ""));
        v.addView(cont, t);
      }
    }
    v.setViewVisibility(R.id.w_empty, cnt == 0 ? View.VISIBLE : View.GONE);

    Intent open = new Intent(ctx, MainActivity.class);
    open.setAction(Intent.ACTION_VIEW);
    open.setData(Uri.parse("geld://add?t=e"));
    open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
    v.setOnClickPendingIntent(android.R.id.background,
        PendingIntent.getActivity(ctx, id * 20, open, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
    m.updateAppWidget(id, v);
  }
}
JAVA

# Je Größe ein eigener Widget-Typ (in der Widget-Auswahl ausgeblendet), damit die App ein Widget direkt in der gewählten Größe hinzufügen kann
GW_SIZES="11 21 12 31 22 41 13 32 42 23 43"
for sz in $GW_SIZES; do echo "package de.geld.app; public class GW$sz extends GeldWidget {}" > "android/app/src/main/java/de/geld/app/GW$sz.java"; done
{
  echo 'package de.geld.app;'
  echo 'final class GeldWidgets {'
  printf '  static final Class<?>[] ALL = {GeldWidget.class'
  for sz in $GW_SIZES; do printf ', GW%s.class' "$sz"; done
  echo '};'
  echo '}'
} > android/app/src/main/java/de/geld/app/GeldWidgets.java

R=android/app/src/main/res
mkdir -p "$R/layout" "$R/xml" "$R/drawable" "$R/values" "$R/values-night"
cat > "$R/layout/widget_geld.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<FrameLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@android:id/background"
    android:layout_width="match_parent"
    android:layout_height="match_parent">

    <FrameLayout
        android:id="@+id/w_box"
        android:layout_width="match_parent"
        android:layout_height="match_parent"
        android:background="@drawable/widget_bg"
        android:padding="10dp">

        <LinearLayout
            android:id="@+id/w_v"
            android:layout_width="match_parent"
            android:layout_height="match_parent"
            android:gravity="center_vertical"
            android:orientation="vertical" />

        <LinearLayout
            android:id="@+id/w_h"
            android:layout_width="match_parent"
            android:layout_height="match_parent"
            android:gravity="center_vertical"
            android:orientation="horizontal"
            android:visibility="gone" />

        <TextView
            android:id="@+id/w_empty"
            android:layout_width="match_parent"
            android:layout_height="wrap_content"
            android:layout_gravity="center"
            android:gravity="center"
            android:text="Geld öffnen, um das Widget einzurichten"
            android:textColor="@color/widget_sub"
            android:textSize="12sp"
            android:visibility="gone" />
    </FrameLayout>
</FrameLayout>
XML

cat > "$R/layout/widget_preview.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:background="@drawable/widget_bg"
    android:gravity="center_vertical"
    android:orientation="horizontal"
    android:padding="10dp">
    <LinearLayout
        android:layout_width="0dp"
        android:layout_height="wrap_content"
        android:layout_weight="1"
        android:orientation="vertical">
        <TextView android:layout_width="wrap_content" android:layout_height="wrap_content" android:text="Ausgaben im Monat" android:textColor="@color/widget_sub" android:textSize="11sp" />
        <TextView android:layout_width="wrap_content" android:layout_height="wrap_content" android:text="316,40 €" android:textColor="@color/widget_text" android:textSize="20sp" android:textStyle="bold" />
    </LinearLayout>
    <TextView
        android:layout_width="0dp"
        android:layout_height="32dp"
        android:layout_weight="1"
        android:background="@drawable/widget_btn"
        android:gravity="center"
        android:text="+ Ausgabe"
        android:textColor="#FFFFFFFF"
        android:textStyle="bold" />
</LinearLayout>
XML

# Bausteine: Wert-Elemente in 3 Größen, je hochkant (v) und nebeneinander (h)
for o in v h; do
  for z in s:20:16 m:28:22 l:40:32; do
    IFS=: read -r n vh mx <<< "$z"
    if [ "$o" = v ]; then WL='android:layout_width="match_parent"'; else WL='android:layout_width="0dp" android:layout_weight="1"'; fi
    cat > "$R/layout/widget_it_${o}_${n}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@+id/wi"
    $WL
    android:layout_height="wrap_content"
    android:orientation="vertical"
    android:paddingLeft="3dp"
    android:paddingRight="3dp"
    android:paddingTop="2dp"
    android:paddingBottom="2dp">
    <TextView
        android:id="@+id/wl"
        android:layout_width="match_parent"
        android:layout_height="14dp"
        android:ellipsize="end"
        android:includeFontPadding="false"
        android:maxLines="1"
        android:textColor="@color/widget_sub"
        android:textSize="11sp" />
    <TextView
        android:id="@+id/wv"
        android:layout_width="match_parent"
        android:layout_height="${vh}dp"
        android:autoSizeMaxTextSize="${mx}sp"
        android:autoSizeMinTextSize="9sp"
        android:autoSizeStepGranularity="1sp"
        android:autoSizeTextType="uniform"
        android:gravity="center_vertical"
        android:includeFontPadding="false"
        android:maxLines="1"
        android:textColor="@color/widget_text"
        android:textSize="${mx}sp"
        android:textStyle="bold" />
</LinearLayout>
XML
  done
done
for o in v h; do
  if [ "$o" = v ]; then WL='android:layout_width="match_parent" android:layout_height="34dp" android:layout_marginTop="1dp" android:layout_marginBottom="1dp"'; else WL='android:layout_width="0dp" android:layout_weight="1" android:layout_height="32dp" android:layout_marginLeft="3dp" android:layout_marginRight="3dp"'; fi
  cat > "$R/layout/widget_bt_${o}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<TextView xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@+id/wb"
    $WL
    android:autoSizeMaxTextSize="14sp"
    android:autoSizeMinTextSize="9sp"
    android:autoSizeStepGranularity="1sp"
    android:autoSizeTextType="uniform"
    android:background="@drawable/widget_btn"
    android:gravity="center"
    android:maxLines="1"
    android:paddingLeft="6dp"
    android:paddingRight="6dp"
    android:textColor="#FFFFFFFF"
    android:textSize="14sp"
    android:textStyle="bold" />
XML
done

# Blasen: Bild (vom Widget gezeichnet) mit drei Tippflächen darüber
for o in v h; do
  for z in s:70:150:58:2.7 m:100:190:90:3.4 l:140:240:130:4.3 x:200:300:180:5.4; do
    IFS=: read -r n vh hw hh wt <<< "$z"
    if [ "$o" = v ]; then WL="android:layout_width=\"match_parent\" android:layout_height=\"${vh}dp\""; else WL="android:layout_width=\"0dp\" android:layout_weight=\"$wt\" android:layout_height=\"${hh}dp\""; fi
    cat > "$R/layout/widget_bub_${o}_${n}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<FrameLayout xmlns:android="http://schemas.android.com/apk/res/android"
    $WL>
    <ImageView
        android:id="@+id/bimg"
        android:layout_width="match_parent"
        android:layout_height="match_parent"
        android:scaleType="fitCenter" />
    <LinearLayout
        android:layout_width="match_parent"
        android:layout_height="match_parent"
        android:orientation="horizontal">
        <FrameLayout android:id="@+id/bz1" android:layout_width="0dp" android:layout_height="match_parent" android:layout_weight="1" />
        <FrameLayout android:id="@+id/bz2" android:layout_width="0dp" android:layout_height="match_parent" android:layout_weight="1" />
        <FrameLayout android:id="@+id/bz3" android:layout_width="0dp" android:layout_height="match_parent" android:layout_weight="1" />
    </LinearLayout>
</FrameLayout>
XML
    cat > "$R/layout/widget_bubp_${o}_${n}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<FrameLayout xmlns:android="http://schemas.android.com/apk/res/android"
    $WL>
    <ImageView
        android:id="@+id/bimg"
        android:layout_width="match_parent"
        android:layout_height="match_parent"
        android:scaleType="fitCenter" />
    <LinearLayout
        android:layout_width="match_parent"
        android:layout_height="match_parent"
        android:orientation="vertical">
        <LinearLayout android:id="@+id/bzt" android:layout_width="match_parent" android:layout_height="0dp" android:layout_weight="1" android:orientation="horizontal">
            <FrameLayout android:id="@+id/bz1" android:layout_width="0dp" android:layout_height="match_parent" android:layout_weight="1" />
            <FrameLayout android:id="@+id/bz3" android:layout_width="0dp" android:layout_height="match_parent" android:layout_weight="1" />
        </LinearLayout>
        <FrameLayout android:id="@+id/bz2" android:layout_width="match_parent" android:layout_height="0dp" android:layout_weight="1" />
    </LinearLayout>
</FrameLayout>
XML
  done
done
for x in l:FF4A7DFF s:FF9B6BFF; do
  IFS=: read -r c col <<< "$x"
  cat > "$R/drawable/widget_btn_${c}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#${col}" />
    <corners android:radius="16dp" />
</shape>
XML
done
# Varianten mit Schrift-Kontur (Option „Mit Kontur“): gleiche Vorlage, jeder Text bekommt eine dezente Umrandung
# Varianten: _d (Dunkel, weiße Schrift), _l (Hell, dunkle Schrift), jeweils auch mit Kontur (_o)
for f in "$R"/layout/widget_geld.xml "$R"/layout/widget_it_*.xml "$R"/layout/widget_bt_*.xml; do
  b="${f%.xml}"
  sed 's#@color/widget_text#@color/wd_text#g; s#@color/widget_sub#@color/wd_sub#g' "$f" > "${b}_d.xml"
  sed 's#@color/widget_text#@color/wl_text#g; s#@color/widget_sub#@color/wl_sub#g' "$f" > "${b}_l.xml"
  sed 's#<TextView#<TextView android:shadowColor="@color/widget_ol" android:shadowDx="0" android:shadowDy="0" android:shadowRadius="4"#g' "$f" > "${b}_o.xml"
  sed 's#<TextView#<TextView android:shadowColor="@color/wd_ol" android:shadowDx="0" android:shadowDy="0" android:shadowRadius="5"#g' "${b}_d.xml" > "${b}_d_o.xml"
  sed 's#<TextView#<TextView android:shadowColor="@color/wl_ol" android:shadowDx="0" android:shadowDy="0" android:shadowRadius="2.5"#g' "${b}_l.xml" > "${b}_l_o.xml"
done
for o in v h; do
  if [ "$o" = v ]; then PW='android:layout_width="match_parent" android:layout_height="wrap_content"'; else PW='android:layout_width="wrap_content" android:layout_height="match_parent" android:layout_marginLeft="3dp" android:layout_marginRight="3dp"'; fi
  cat > "$R/layout/widget_pet_${o}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@+id/wpw"
    $PW
    android:gravity="center"
    android:orientation="horizontal">
    <ImageView
        android:id="@+id/wpi"
        android:layout_width="wrap_content"
        android:layout_height="wrap_content"
        android:contentDescription="Tierchen" />
</LinearLayout>
XML
done
for sz in $GW_SIZES; do
  c=${sz:0:1}; r=${sz:1:1}
  cat > "$R/xml/widget_info_${sz}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android"
    android:description="@string/widget_desc"
    android:initialLayout="@layout/widget_geld"
    android:minHeight="$((70*r-30))dp"
    android:minResizeHeight="40dp"
    android:minResizeWidth="40dp"
    android:minWidth="$((70*c-30))dp"
    android:previewLayout="@layout/widget_preview"
    android:resizeMode="horizontal|vertical"
    android:targetCellHeight="$r"
    android:targetCellWidth="$c"
    android:updatePeriodMillis="3600000"
    android:widgetCategory="home_screen"
    android:widgetFeatures="hide_from_picker" />
XML
done

cat > "$R/drawable/ic_stat_geld.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp" android:height="24dp" android:viewportWidth="24" android:viewportHeight="24">
    <path android:fillColor="#FFFFFFFF" android:pathData="M5,5h12a2,2 0,0 1,2 2v1h-4.5a3.5,3.5 0,0 0,0 7H19v1a2,2 0,0 1,-2 2H5a3,3 0,0 1,-3 -3V8a3,3 0,0 1,3 -3z" />
    <path android:fillColor="#FFFFFFFF" android:pathData="M14.5,10H21a1,1 0,0 1,1 1v1a1,1 0,0 1,-1 1h-6.5a1.5,1.5 0,0 1,0 -3z" />
</vector>
XML

cat > "$R/drawable/widget_bg.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="@color/widget_glass" />
    <corners android:radius="24dp" />
    <stroke android:width="1dp" android:color="#59FFFFFF" />
</shape>
XML
for v in d:40000000:26FFFFFF l:66FFFFFF:59FFFFFF; do
  IFS=: read -r n fc sc <<< "$v"
  cat > "$R/drawable/widget_bg_${n}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#${fc}" />
    <corners android:radius="24dp" />
    <stroke android:width="1dp" android:color="#${sc}" />
</shape>
XML
done
for v in d:FF1C1C1E l:FFF2F2F7; do
  IFS=: read -r n fc <<< "$v"
  cat > "$R/drawable/widget_bg_solid_${n}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#${fc}" />
    <corners android:radius="24dp" />
</shape>
XML
done
cat > "$R/drawable/widget_bg_clear.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#00000000" />
    <corners android:radius="24dp" />
</shape>
XML
cat > "$R/drawable/widget_bg_solid.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="@color/widget_solid" />
    <corners android:radius="24dp" />
</shape>
XML
cat > "$R/drawable/widget_btn.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#FFFF5B5B" />
    <corners android:radius="16dp" />
</shape>
XML
cat > "$R/drawable/widget_btn_i.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#FF2FB45A" />
    <corners android:radius="16dp" />
</shape>
XML
# v43: Knopf-Designs aus dem Bonusprogramm – je Design hell, dunkel und automatisch (über -night)
mkdir -p "$R/drawable-night" "$R/values-night"
ksd(){ cat > "$1" <<XML
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#$2" />
    <stroke android:width="1dp" android:color="#$3" />
    <corners android:radius="16dp" />
</shape>
XML
}
printf '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n' > "$R/values/widget_ks.xml"
printf '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n' > "$R/values-night/widget_ks.xml"
while IFS='|' read -r k bl fl rl bd fd rd; do
  [ -z "$k" ] && continue
  ksd "$R/drawable/widget_ks_${k}.xml" "$bl" "$rl"
  ksd "$R/drawable-night/widget_ks_${k}.xml" "$bd" "$rd"
  ksd "$R/drawable/widget_ks_${k}_l.xml" "$bl" "$rl"
  ksd "$R/drawable/widget_ks_${k}_d.xml" "$bd" "$rd"
  printf '    <color name="wks_%s">#%s</color>\n    <color name="wks_%s_l">#%s</color>\n    <color name="wks_%s_d">#%s</color>\n' "$k" "$fl" "$k" "$fl" "$k" "$fd" >> "$R/values/widget_ks.xml"
  printf '    <color name="wks_%s">#%s</color>\n' "$k" "$fd" >> "$R/values-night/widget_ks.xml"
done <<'KS'
wasser|FFE3F2FF|FF1769B5|241769B5|FF13263A|FF8FD0FF|298FD0FF
pastell|FFFDEBF3|FFC2457C|1FC2457C|FF2B1A24|FFFFB3D1|24FFB3D1
holz|FFF3E5D2|FF7A4A1E|247A4A1E|FF2A2017|FFE8C39A|24E8C39A
neon|FFFFFFFF|FF0A9FB8|730A9FB8|FF10131F|FF6FF3FF|6B6FF3FF
marmor|FFFBFBFC|FF3C4050|1A3C4050|FF23252D|FFE6E8EF|1AE6E8EF
sterne|FFEEF0FB|FF4B4FA8|1F4B4FA8|FF151936|FFE7E9FF|1FE7E9FF
gold|FFFBF1D4|FF8A6200|298A6200|FF2A2210|FFFFD666|2EFFD666
bonbon|FFFFF1F6|FFD23F78|1FD23F78|FF2A1620|FFFF9FC4|24FF9FC4
pixel|FFF1F4EF|FF2E7D32|382E7D32|FF1B201B|FF9CFF57|389CFF57
eis|FFEEF8FF|FF2F86C2|292F86C2|FF142433|FFBFE6FF|2EBFE6FF
lava|FFFFF0E8|FFC2410C|29C2410C|FF26120D|FFFF9A5A|33FF9A5A
wolke|FFF7FBFF|FF4B6B8F|1F4B6B8F|FF1D2530|FFD7E6F7|1FD7E6F7
perlmutt|FFFAF7FF|FF7A6AA8|247A6AA8|FF231F2B|FFE8DCFF|24E8DCFF
geist|FFF6F4FD|FF6B5CA8|1F6B5CA8|FF1A1726|FFD9D0FF|24D9D0FF
galaxie|FFF3EEFE|FF6A3FD1|246A3FD1|FF160F2E|FFE5C8FF|29E5C8FF
licht|FFFFFBEA|FFA87200|29A87200|FF241D0C|FFFFE27A|33FFE27A
herz|FFFFF0F4|FFD6336C|24D6336C|FF2A1219|FFFF8FB0|29FF8FB0
ei|FFFFFAF0|FFA06D00|24A06D00|FF26220F|FFFFE58A|29FFE58A
sand|FFFBF3E3|FF9A6B2C|249A6B2C|FF28221A|FFF2D6A6|24F2D6A6
kuerbis|FFFFF2E6|FFC2410C|24C2410C|FF2A1608|FFFFA94D|29FFA94D
KS
printf '</resources>\n' >> "$R/values/widget_ks.xml"
printf '</resources>\n' >> "$R/values-night/widget_ks.xml"
cat > "$R/values/widget_colors.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="widget_text">#FF1C1C1E</color>
    <color name="widget_sub">#B31C1C1E</color>
    <color name="widget_glass">#40FFFFFF</color>
    <color name="widget_solid">#FFF2F2F7</color>
    <color name="widget_ol">#80FFFFFF</color>
    <color name="wd_text">#FFFFFFFF</color>
    <color name="wd_sub">#B3FFFFFF</color>
    <color name="wd_ol">#B3000000</color>
    <color name="wl_text">#FF1C1C1E</color>
    <color name="wl_sub">#B31C1C1E</color>
    <color name="wl_ol">#73FFFFFF</color>
</resources>
XML
cat > "$R/values-night/widget_colors.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="widget_text">#FFFFFFFF</color>
    <color name="widget_sub">#B3FFFFFF</color>
    <color name="widget_glass">#33FFFFFF</color>
    <color name="widget_solid">#FF1C1C1E</color>
    <color name="widget_ol">#B3000000</color>
</resources>
XML
cat > "$R/values/widget_strings.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="widget_desc">Monatsstand und Knopf für eine neue Ausgabe</string>
</resources>
XML
cat > "$R/xml/widget_info.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android"
    android:description="@string/widget_desc"
    android:initialLayout="@layout/widget_geld"
    android:minHeight="40dp"
    android:minResizeHeight="40dp"
    android:minResizeWidth="40dp"
    android:minWidth="110dp"
    android:previewLayout="@layout/widget_preview"
    android:resizeMode="horizontal|vertical"
    android:targetCellHeight="1"
    android:targetCellWidth="2"
    android:updatePeriodMillis="3600000"
    android:widgetCategory="home_screen" />
XML

# Widget im Manifest anmelden
python3 - <<'PY'
p='android/app/src/main/AndroidManifest.xml'
s=open(p,encoding='utf-8').read()
rcv='        <receiver android:name=".GeldWidget" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info" />\n        </receiver>\n        <receiver android:name=".GW11" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_11" />\n        </receiver>\n        <receiver android:name=".GW21" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_21" />\n        </receiver>\n        <receiver android:name=".GW12" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_12" />\n        </receiver>\n        <receiver android:name=".GW31" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_31" />\n        </receiver>\n        <receiver android:name=".GW22" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_22" />\n        </receiver>\n        <receiver android:name=".GW41" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_41" />\n        </receiver>\n        <receiver android:name=".GW13" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_13" />\n        </receiver>\n        <receiver android:name=".GW32" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_32" />\n        </receiver>\n        <receiver android:name=".GW42" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_42" />\n        </receiver>\n        <receiver android:name=".GW23" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_23" />\n        </receiver>\n        <receiver android:name=".GW43" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_43" />\n        </receiver>\n        <provider android:name=".ApkProvider" android:authorities="${applicationId}.geldapk" android:exported="false" android:grantUriPermissions="true">\n            <meta-data android:name="android.support.FILE_PROVIDER_PATHS" android:resource="@xml/geld_apk_paths" />\n        </provider>\n    </application>'
if 'GeldWidget' not in s:
    assert s.count('</application>')==1
    s=s.replace('</application>', rcv)
open(p,'w',encoding='utf-8').write(s)
print('Widget im Manifest angemeldet')
PY

# Vibration erlauben
sed -i 's#</manifest>#    <uses-permission android:name="android.permission.VIBRATE" />\n    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />\n    <uses-permission android:name="android.permission.SCHEDULE_EXACT_ALARM" />\n    <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />\n    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />\n</manifest>#' android/app/src/main/AndroidManifest.xml

# Fester Signaturschlüssel: Nur so kann eine neue APK die installierte App aktualisieren (ohne Löschen).
# Der Schlüssel kommt aus dem GitHub-Secret GELD_KEYSTORE (Base64-Text).
if [ -n "$GELD_KEYSTORE" ]; then
  echo "$GELD_KEYSTORE" | tr -d ' \r\n' | base64 -d > android/app/geld.keystore
  cat >> android/app/build.gradle <<'GRADLE'

android {
    signingConfigs {
        geld {
            storeFile file("geld.keystore")
            storePassword "android"
            keyAlias "androiddebugkey"
            keyPassword "android"
        }
    }
    buildTypes {
        debug { signingConfig signingConfigs.geld }
        release { signingConfig signingConfigs.geld }
    }
}
GRADLE
  echo "Signatur: fester Schlüssel aus dem Secret GELD_KEYSTORE"
else
  echo "::warning::Secret GELD_KEYSTORE fehlt – die APK bekommt einen zufälligen Schlüssel und kann die installierte App nicht aktualisieren."
fi

# Versionsnummer steigt mit jedem Build, damit Android die neue APK als Update erkennt
N=${GITHUB_RUN_NUMBER:-1}
sed -i -E "s/versionCode [0-9]+/versionCode $N/; s/versionName \"[^\"]*\"/versionName \"1.$N\"/" android/app/build.gradle

npx cap sync android
cd android
chmod +x gradlew
if [ -n "$GELD_KEYSTORE" ]; then ./gradlew assembleRelease; else ./gradlew assembleDebug; fi
cd ..
mkdir -p out
if [ -n "$GELD_KEYSTORE" ]; then
  cp android/app/build/outputs/apk/release/app-release.apk out/geld-app.apk
else
  cp android/app/build/outputs/apk/debug/app-debug.apk out/geld-app.apk
fi
ls -la out
