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
    registerPlugin(AppIconPlugin.class);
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
  static final int NAT = 15;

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

cat > android/app/src/main/java/de/geld/app/AppIconPlugin.java <<'JAVA'
package de.geld.app;

import android.content.ComponentName;
import android.content.pm.PackageManager;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

/* v44: wählbares App-Symbol – genau ein Alias ist aktiv, alle anderen aus */
@CapacitorPlugin(name = "AppIcon")
public class AppIconPlugin extends Plugin {
  static final String[] IDS = {"eur_std","eur_neon","eur_gold","eur_mint","usd_std","usd_neon","usd_gold","usd_mint","gbp_std","gbp_neon","gbp_gold","gbp_mint","jpy_std","jpy_neon","jpy_gold","jpy_mint"};

  private ComponentName cn(String id) { return new ComponentName(getContext().getPackageName(), "de.geld.app.Ico_" + id); }

  @PluginMethod
  public void get(PluginCall call) {
    PackageManager pm = getContext().getPackageManager();
    String cur = "eur_std";
    for (String x : IDS) {
      if ("eur_std".equals(x)) continue;
      if (pm.getComponentEnabledSetting(cn(x)) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED) { cur = x; break; }
    }
    JSObject o = new JSObject();
    o.put("id", cur);
    call.resolve(o);
  }

  @PluginMethod
  public void set(PluginCall call) {
    String id = call.getString("id", "eur_std");
    boolean ok = false;
    for (String x : IDS) if (x.equals(id)) ok = true;
    if (!ok) { call.reject("unknown"); return; }
    PackageManager pm = getContext().getPackageManager();
    try {
      pm.setComponentEnabledSetting(cn(id), PackageManager.COMPONENT_ENABLED_STATE_ENABLED, PackageManager.DONT_KILL_APP);
      for (String x : IDS) if (!x.equals(id)) pm.setComponentEnabledSetting(cn(x), PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP);
      JSObject o = new JSObject();
      o.put("id", id);
      call.resolve(o);
    } catch (Exception e) {
      call.reject(String.valueOf(e.getMessage()));
    }
  }
}
JAVA

# v44: Bilder für das wählbare App-Symbol (Zeichen × Stil)
R=android/app/src/main/res
mkdir -p "$R/drawable-nodpi" "$R/mipmap-anydpi-v26" "$R/mipmap" "$R/values"
printf '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n' > "$R/values/ico_colors.xml"
while read -r iid ibg ib; do
  [ -z "$iid" ] && continue
  printf '%s' "$ib" | base64 -d > "$R/drawable-nodpi/ico_${iid}_fg.png"
  printf '    <color name="ico_%s_bg">#%s</color>\n' "$iid" "$ibg" >> "$R/values/ico_colors.xml"
  cat > "$R/mipmap-anydpi-v26/ico_${iid}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ico_${iid}_bg"/>
    <foreground android:drawable="@drawable/ico_${iid}_fg"/>
</adaptive-icon>
XML
  cat > "$R/mipmap/ico_${iid}.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item><shape android:shape="oval"><solid android:color="@color/ico_${iid}_bg"/></shape></item>
    <item android:drawable="@drawable/ico_${iid}_fg"/>
</layer-list>
XML
done <<'ICONS'
eur_neon 140b28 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
eur_gold 1b2233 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
eur_mint c9f2df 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
usd_std FF5B5B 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
usd_neon 140b28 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
usd_gold 1b2233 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
usd_mint c9f2df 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
gbp_std FF5B5B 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
gbp_neon 140b28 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
gbp_gold 1b2233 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
gbp_mint c9f2df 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
jpy_std FF5B5B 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
jpy_neon 140b28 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
jpy_gold 1b2233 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
jpy_mint c9f2df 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
ICONS
printf '</resources>\n' >> "$R/values/ico_colors.xml"

# v44: Start-Eintrag über Aliase – Standard-Symbol aktiv, die anderen aus
python3 - <<'PY'
import re
p='android/app/src/main/AndroidManifest.xml'
s=open(p,encoding='utf-8').read()
IDS=['eur_std','eur_neon','eur_gold','eur_mint','usd_std','usd_neon','usd_gold','usd_mint','gbp_std','gbp_neon','gbp_gold','gbp_mint','jpy_std','jpy_neon','jpy_gold','jpy_mint']
if 'Ico_eur_std' not in s:
    m=re.search(r'\s*<intent-filter>\s*<action android:name="android.intent.action.MAIN"\s*/>\s*<category android:name="android.intent.category.LAUNCHER"\s*/>\s*</intent-filter>',s)
    assert m, 'LAUNCHER-Filter nicht gefunden'
    s=s[:m.start()]+s[m.end():]
    al=''
    for i in IDS:
        ic='@mipmap/ic_launcher' if i=='eur_std' else '@mipmap/ico_'+i
        al+='        <activity-alias android:name=".Ico_%s" android:targetActivity=".MainActivity" android:enabled="%s" android:exported="true" android:icon="%s" android:roundIcon="%s">\n            <intent-filter>\n                <action android:name="android.intent.action.MAIN" />\n                <category android:name="android.intent.category.LAUNCHER" />\n            </intent-filter>\n        </activity-alias>\n'%(i,'true' if i=='eur_std' else 'false',ic,ic)
    assert s.count('</application>')==1
    s=s.replace('</application>',al+'    </application>')
open(p,'w',encoding='utf-8').write(s)
print('App-Symbole im Manifest angemeldet')
PY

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
# v44: dein Begleiter als großes Bild in den Bonus-Benachrichtigungen
mkdir -p "$R/drawable-nodpi"
while read -r pid pb; do [ -z "$pid" ] && continue; printf '%s' "$pb" | base64 -d > "$R/drawable-nodpi/pet_${pid}.png"; done <<'PETS'
klecks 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
maus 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
hamster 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
hase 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
kueken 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
frosch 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
kroete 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
schnecke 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
kaefer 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
biene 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
fisch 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
igel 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
hoernchen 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
pinguin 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
katze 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
hund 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
schwein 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
fuchs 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
eule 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
koala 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
panda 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
otter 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
papagei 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
krake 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
flamingo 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
faultier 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
wal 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
loewe iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEVvZWpmUD+WkZr9zafp4tU+MDZ8d4K+fzK+gDK/v0C8kEjMZjPMkz3Lkz///wAAAAD2vFHPeC7+8NDLmkP2yXUAAAArITPXp0/5pGXRiDfmmknlu2zpqUzOdy7Qkj3QdyzQdy3Pdy7Pdy7bsmX3wFvOdy395LP868j61o91Wj3TdSr/AABPRlHWgCf/eor52qpHNzdzaWuMa0GUhnvImUH/gAA8NERCOUbhlj2PTF3KmkJrRBpiSzqFeXOqYSWzhji2i0jNmjrPmkLDtKLVx6+RWGOVcUK+birLm0HLmkLKmkLKm0Lar2D/VQDjcRz7+/xAJQt0Qhh9Q1SWViGjXSOwWWmyZyehe0W9kD6pnZCtqrHAjjzFkz/esFvNy8/U0tZFQDUOAAAAYHRSTlP/////////sbEE/wV9uwEA//7//v8j/////v///9D+LU9xi///rf////8YAf8I////////0wL/////VDv//3aU/xIR/////6c2dJar/wMJ/zBE/1xs/4j/tf//vtf///9gGCRaAAAG50lEQVR42u2baXebOBSG3WWmswcCRcVm9YKJ44ztJM7StEnTpPu+7+3//xcjCQSS2CRM2zPncD8RwHofrq6u1nTWfrJ1WoAWoAVoAVqAFqAFaAFagBagBWgBWoD/N8By4rqT5c8CcH1bxWb77k8AmIxUykbujwbwVM68Hwqw6asZ8ze/N8ATt2/DWrftvpujDwnS50++A8DSU8XN9pYNA2x6tiplttcsgKvKmj1pEkBeH5rbHMBTuw6A/bQxgL5ay/pNAbhqTXMbAhjVBRg1A1DbAUIuEADw6wP4TQAsoxowTVNcmLw8Wq4KMPGx/IGlILO6IupdJXr5ACP4kxUAtiLvm0pqB8xnmg40k3HOAfVydNt/WhfAjfKPo9BmRdoagPZFUXrIBoPHQIsoLOZlJ8pIbj2AuPtj9RWli8W5m7qu9xBEl7tvVo5WOlWtz+SKtACwlDwbQoZB5plZ1R4LASZxnVq8vFJsyA8cghUXM5EGGLEOsLrdrlUuHyNAL+CXWReMZAFcxgGoxG63Uj6qCB0A/LrFuMCVBCD5Pw48UX1SD/gH0d8VXWMBwJZKA1gS+hSBRQOom1IAHgMgpU8RMACuFIDPAxS0vcJAwAQMgC8F0OcAgCJlOgpFDqBfDwB/uIz/6VqgW0FdADNKP4pSg8Ci8oAsQDoIQaXI6+N8MKAdIBkD6TzMrKUfhwHlgKIOqVM5DjwAtQCiMDioHB8WZUJqKlJPP3IBNU2RyoT0/F+zlNoEPa1y/aBTORCu6YCMCwqisFO1/uLUBsAucKpWcTplPdFKDsi6QN0SBKArwFwRYGBWVEIOwCYNnQ3B7bmxoeXpaRvGfJtPRrpGl7YpBOCW1YA2Nwxj39jO6m/DB8Z0rpXVgSsE0C8DuAFVLj571snUDIAP9i4/+3qDr4OKFYNO+WycDwEkY+wtPn7cznfAxa9TwAL0zPL5eqc0CWZC4JYR2w0lxzXYbrFBQOeivHRYAcB7eoPIGDxA8mCjJAhWBtBQBWR1YrL96Im2KsCoOARQRX/7lXIBdPIQX/xiGJ1v0YO7xZlgtCqAcnduLLALYCoYhsF4Hdo4CIcoCewt0IP53ZJUJNYKqERofuGr+g9SAcMQq0c2hggbmQrINgNfCGCiqsyIMBsGUF+n5DGCrlzI6GcA7JEn0hekdUCvDVjXoOGm+A4Q/fOdzmLnnBCAd7gJovesgkSQ3VvplI7HHFaeIIRB/Nk30UcvYmcEIZFPEHS+R0Ze2KoeDyRRoPUIwLXEFD1IPb9zYb6T/hXo9HsxANsdZSKxUzo3TgCstOBZrPZhcTnywM54tvgQ35yl71lFAKoAwFacjBwEYDEeuEQ+d9/Yn0aBP90zpuTuJcYDSi9bBdxqScGo+IlNADRoICWYJf4+30+yr7F/ntyepfoA/baXBfDE1wdMXIaWdkkB3fKmRH9Kt8kgidvot4PMCutSfGZkarGRds20fRgBL9+8eWkYN5nbOskYsfEAtsTc0OEAAkbpzLjzL7RD44y5HXAATukWZ+nsOHGAlucA2AgPMcAOd1tnATgX9NfqA8w4pfWzO4eHd874u7NcADt/clAKoHEA43UhG3MAUSLoe2hV+y+p9QEOYLguaMM8AH8NXV6XWh9ISgC5IVBoURAAFsCTAnBZAKUOgM4CuKfo8r7U+gDrAMkqgKNBGsBee4Aub4sCeHQrILlNKgj1hAC3Au82unwkvlqeugCQ1KaEYgBh0hMDygEPc0OgGMCNU6EDYEGKVBDoRB/OSpw4EbrXkf7u7xI7JmSVwhyQoTefigssSPR1QJKgh/WzIVi6Z0QmqaCXEAwFomA8TPSTaVkf+z8nAsp3zYgPUCXowpWgp/rxpMj8Ow7mU9l9Q3eUIQgFIjDRN/HWImmMu7dr7Jx6GMF8jAocihDoRB7qa4zl61fvHf+Jti9RIBKEUgJdL9J/cFp797yPx2a9qFwUiWFBKI7DQv2HpyufHwADPUHQc5tjkMrDDAS3lSPP7z56cP+flc4PxKtm2qCXlD8chhxDQH09/HyndKNK9ghHkhAoBGhhOAsiC2l1KA8kTrGIAGwlQ2QOIc+gfDIKnDR1jIfqGkEpA9y9BlQH2NxJKp8aosO9+0EOBDpFAACghuL+WoNnyfrUHCGhGMCzC0gZSiNtuuE5gseYxI/zedQYPRlu46aGznBkH6le0+cJj0acDDPhcTj9e0eNnie8iu3Fbw7zjezBHRrtyovoF80AXKXs6OTTZ5jc3p/kHK+zT97vatrnTydH9C8aBkjtHq9/L/+9Jqogv+TXrBNe19QXDMLcwo8TBPu4prrkueKMwvNXx2/fHr96Xk96tZPVV1cRbf+/oAVoAWj7D58DTEjfodMKAAAAAElFTkSuQmCC
tiger iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEWkZFj5nCaqnJ9oXmXPeC/ZdVvxoKtuTTbpmmOUWiK9cSy5hFj/j0AsBgL//wD0y884KR+0czn/tsNAICBhPyZbOyNgN0l8d4L/AADiizkAAAD+mjz+/v40JijQfjIAAAD+sWf1qWPsmEz6pFPZhTb4ilT/07BTOCbljDhuSC/9xZOqaTLNfDDYgzLbhDFmV1CNWTHahDLZjETchzbekUj/59BDLTGdW0bJei/Rd03t6ulTSU7ZgzI4KCA5KSGvZEm8dTf/mzxHOEg5KSE5KSHagy36d4f/mjz8mDs3KCA5KSE8M0SbZDnahTTX1tn9zKT/3MUyKBI5Jx21bSusqK/LezDJxsv/mzv/mzz/mjwsIyNjOTahnaX7vYZkOxZyQ09jGEVvAAAAYHRSTlP/D//+Hv///v9clP8KEQH/Tdb/CJnK//8BkwD+//7+I//+/f79/////v7//81uLP7/jPqx/P///6////9KTpX//kz/dbAU/26WLc3//83///8RK4v/kf8ts9MN////O/8hO/QbAAAHAklEQVR42u2aaVerSBCGiTHud51dAkLTZiOJ2RcTjUadqDfmxv1e1///L6a7GkhDcAIBz5w5h/oSgabfh6rqogSEzf/YhAggAogAIoAIIAKIACKACCACiAAigAggAogAIoAIIAKIACKACOD/AhCL3d/HvE5Kx8bCBIgNfojUfp56mDZ2+hMG/xjEwgI4FCc2sPaeFLuFcrlaLZcL3eKJtXvADT4MB4CfUhRPPxLtbvnLsIKIZTudHU1DqDL8Uu7C5dsGD8IAOBTtdlq4wAdpSSrRDfKbJj9I6OzsVCrVwqlj8GFwgHvHlBmMM6IoMWETAH41VUX0mM3uAwP8MGZCGgJ5ppAlBBxAhmxmyRBFRbXJYEjFoABGALRcKpXKIYyNeXWiqE8AzE1AqCAYrHkLwiwACCpSyIyp7whbnsVwyRYAdQg7qFEE9J2OV8ALpwEBYE1rTJ+PL1FuTAAaRirAYEXVGAH44GdAAJgTXGrPrxK7ZgYgS8aiMAlUFgXYDAawARGY1hcPWNQZAE2BA5EjUBgBxGAjuAdIBJ6n1lea8wDmImARPBsx2AwDIIfFKdONSJSsDTtBLRcKAJQBe/7ZQyG77mZR8FIIPNUBhEWfhlS6FsKoAx/pOvStb7iArsKPQUvx4Vz6FsFh8LvhIJOZB0BUFUXLDEK4HRfncoCxEoohAFTncwC5gRCCanCA2JwOMFwQCwxQzswLAC4oBwU4mdsBzAWVk4AAhUwgAAUVAgJUp6YtpaWsq1twVkqXnAAz03AWQMWhIpP7n9SXStP6tEOQOg3+3kABasEAik4A2nw9JZPxqcjQvvTbbvIu66yGxUAAzhSgvaD0LX5zU3J3wMJdB9tjoBUCATirEG2EwLKii2vADvwlgeAvBSwZyQkguaBBJagEATipOVKQBoDpLE+T9dkR2ZGFsQAARTQd6NEfbi4gO+IjdmBoA1DMLLw82vMP0F3O6raea9iQ4uACZykgReBbnB5oDPlb8sq6EO/CVFfk2JFvgMIyiJVkWxDcctBKD25oKRvfIcYAjunBs/kAqKV1nmCZZnguVR9/Wlr6NK6ncopmLERTX0/DsqQAbB3u0+1jvwDltJXcjV5ie3ub5sSBnhGVcZLa1yViX+HPsSJmdLoEERmW6DUkC6BshUCS9nwCVBHWswDx2G8KzWZT6OkH8nZuN8lsV3h9FcyNem5bPtB7MKz5+EjP2hHWV8xCAC6QHvwBXMAqwPry42tvm1qi3ZbXl0BvIb57w5xzsxtfgF1L63K7nYCBvdfHko75SnTp7gIvAIZfma2kkuyS+2ZFoKWhwxySTK1YAxFrTBX1wphsjw7d9xsCepvhANrthacFdrmjvpUfUn/EnEIOttscANJUrhbDUJ9JiEQsy3KGErQTvWazt3D3yUoAStCg2dZPmrtGdwt0VKJN9TPkVIwmXRlkwZW/ZYhkMEIw1AUy6zjJ2Y30+9/E+tINv3dMWAV9yPSJTXqiz5JLMZrhAdkwo+4pSZt1BAogdOx7FaM2mudaHrh0KwX/DpA3J0nD//9o1y41agiJhNAY2ffW2fODtHlufpNPAl8AXdkCgGdQDgcQu3t6upvaqUDnYgHIXR5g3w9Ay5ojCx5IJT1Zio5tZK2TW3MDWFPIOnRGSY8GPaI+OZvPAT9JuCjbc1DzCqDZs1Be5CqRH4CiNUPGbQ28bWwdZKzTjZbk3O2O7M0DRnvhFUBlz4sdHrjyXQljdgf4DIGmIPP8PyeF8MhXKb61VSF/SUg6YtXIgttJBkiXvgBOmL5mAvhZhnAnxpMInEnuLdG/V8LFlnxBbuomgeY9AlSf/FuE83IL9D9ABro0hbMf0RTIMz+ToO5Fv27pq9i8EV2dv9GReXlpdUGfd/lwgWbqK8jsRY5Y27A/31uzYo0+9hS9lgLF0tcwLQAPe/tG23L+y5zvDYuI+oB1Z7lZ+jn6mNbQ/+38fNI1SccPc785BQLDCTMIns3LJ/ppibejIO+Ou3BVmjaTQNFUSz9r078K9vK6W1Ohw4UV9mY5SJlXTx6M2PSPPz8EfXteRCy08BBeG7suP0Xh9H81M+94f+8yjO8HNv5CKnOvqhHLOUpC/Tsnr+HyxuaHs7O9s4cwP2AoVkwEUFGfyXupOjHyRu9Z4eTVCi5uvsMXFIu3MrYhuJqq1TCWb0/eAaAANyZcIwxvQKj07TW7/xTeAcBs0SnDiqraMGBzBVUwnmrFwwcABlypkc8XNBAmCwMh4ng8aQLfBaAg2wzj/Nptq5XPt1q3a3le/L1C8GHNrpF/2bLsJW8/trYVLoAhs8rLXG/Z7JpHWzV2hgPAy7xctwhEvnW9ujVlq+axF35vyAD+LYwQvKu+xyR8L3WfH7OFLB3sa7pAotH3hBFABMDbP8X2+iulPkVNAAAAAElFTkSuQmCC
einhorn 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
delfin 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
pfau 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
falter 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
rex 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
drache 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
adler iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEXbpy6QaTCWcGHOqaLx2qhsUxb+02h4WkJuXFaJbVaEf4imgCDDliTgrSrAvcP/0C7/xS//xDB3WD97XUV+eIOAQAC+hYUAAAD6+fZdPiXx59gAAAD+xDGWeGEqITN5VDb7zNWPc1yHaFDz6OXx19lrRzBnRixnRinHuKnTxbeql4imi3hpSC+spqjNx8VoRixPR1bb1dD+y0pcPiV5WkKbhHG4ppZbOSJcPST78dddPCNdPiVEO0v1vS5aPSSBXUGXkpptZnKOiZHrtCz/xDD94ZtePiVuNxZmRix4cXxcQCNmRy6AAACRTki5ii68s7DbqSn/xDA6MkNhPCWrkn0UFAAiHAZPJydVORxJMh9fQSpyWBZ3WD10VT16XUdlXmvZYDzsAAAAYHRSTlPz/9v//yP/nv+l/1Bokv8FUJO5fv8E/wD//v4j/v7//v/9/P7++i0W/v76/ZD//0///v+M+fD9GlD/LLH/zmz/////rM3/1wh5/yuyAv///4hw/xL/JigGElqkOozPxf9+McWmAAAFV0lEQVR42u2a13qjOhSFHdvJ9HZawBnM0LHBvcROcZxeJ8kkmd7e/y2ORLOEiZFAZG5YN8kHktaP9t4CgQurf1iFHCAHyAFygBwgB8gBcoAcIAfIAXKAHCAHyAFygBwgXXdD140/BNCyi4N6fXh1NazXB0W79bAA+pNhh8OkDp/oDwVgnAyaXIQ6gxPjIQAe1SvcPVLqf2cOYPxlcgtkPjKyBdDlCrdQiqxnCaAPuFgN9OwAdIsjUF3PCoDMn5KAAsCoc4SqG1kAGBJHLNnIAOCnQg5Q+ckeoGVyFKq1WAMcDzgqCceMAX4odADKD7YA5BVAWwmEAOcVWgDlnCWAYXHUsgyGACcdegD1hCGAxCWQxA5AN5MAmDozAJtLJJsVwL+DZACDC0YALTMZgNliBGBjq2Dz6W4j2rCx+xR7XFZsRgBFdNS9KlA7YmFW2/DMFD1UZASALsMNaN+YPp4HgP7/XGGzY7EBQItQuQE2ex1uby4KDtkVx20pdIVIANBSkQSoOtraPQ0D7LpnfleRNFBbTADs0HU6aocBtvwzDbqVgADgV5RNNbQ9bAYntpCjv5gACLMBpzDP23M+LtnW1CVACkFgAXBr4df58rdj4yXBeOz+Pa1Wd1/OzY11zAAAfxjam6XAuLzSfQvUXTkce2UIS4TysSgeQB9iq5ufaWPH3Fe34ucntkQNdRYA/jKgAME5aN+cwueTMgrwFjyydU5v2tNZO8KFIB6gVXNr+h2UilwgNgezKfIakm4PSAA6w4bqDgsUTdAN/P12qtpodJgA2BrP81rJH/gdGuOA4DBY/Pxm/zndTtIDjHgo7X3RvzJsDzgXAR+g+F5zOo7SArj+kKA0789xh65/mQsRlDz/eIIYgDPel2apQHPPAW4QxmihwnaWFnTcSAOwzs8kRj4FHWIZEGjmzx8tpwDYRAD46O0p8F+Z35eh/TaTA4zQcfjo7WE34vo5Fes4SgyATQCvRgOMo97a8sRTsAhgAxuGp9gf4gD8ekKAHj5MkxygiffsJQP4jI9yTwiid8ahrseJAEIR0Gg2RRre9ywRwAQfRKABkPG+k0QAeA3wVG+J6jxpHSwAOMIHqVHtS/G+R0kA1kMpYDaJX1RVmmYoCb4kAAjnoAgkV2JfFyoVCbYU8d4bCQDO8CFEF4BAMmwokS5FpCFwJkDcIQHYAQ0lQUsN8CUCQCTwV+EECAJeiLcJAD5H+ItqPEDZmQBBwLLgImUZapIHYMYDmCBSwF+QtJRliN6LREl2Aax4AMudAAygl/JeMLFlYYe0DGSYAUB9e5LyXhBMwWjV6AteEMpx/jU3AIKgGcHdpJf0icgh2IQlBKZAJouB5QYATAAs5c04/7in4tGGm7/LfckjqMVNgBsAWXN35hcbo1smn2x0WNoQQFgMIEheAHTWX81sn2C4yH/o+fftVdYAxzC2csxaYHr+fgCYfrjUIYGzHtybBjXB99ez+Has9+H1SWBBKN1z/Qn86b6ee0ucvBNZjMMk/nS/HzC8GhOkQSgRlErN8vz7mpHV7wdeHxSWZC/NhLsacIXWUDN7SVwqHLzOBODVG7gTL4gBgnBXMmtAZunOPyL1xQJs9eZVBgAfvLcxlwAhYEAlAftLr9GHDAAOgldiIBBzDJL0GEx+0OQgUwDIcLnUlyEGFPhHXLosoOcPMgzBDOLrpPft/Pxbb/K1ED6XRQg+7eMe28trgZa38XP7n9gCeDbPUZvrj2uIPl6jaM+9o2wAUJ/v1/sAYnv/xbO1OT174Z67/o4eZQxALxYhyNSfMAmzcqe8FzC2Tvej1lSm+Q+bc4AcANX/7N8mRXlg0Z0AAAAASUVORK5CYII=
schwan iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEUAAAD5+v3m6fIAAAD/01vZ3OcqITPc3N3/0dz7hzzb29v/01v42eP/6a3m6O76+/3c3Nzb29vV193n6vNPR1aqp67b29vzx9bm6vREPEy1YivIytLKyMzX2+Xl6vPl6fOMh5DY2Nj/1lP/1FptZ3OWkpvJbC/b29v6tYn/1Fvm6vTl6fNmaG95c3+9wcrY3ej9p3D/1Fv/1Fz/01v55dk6MkNjXGr/lVD9n2EUFBR8doGMj5mZmZmdmaGlqbKxsbG+vr65try5vMbeeDTfhEjAvcPY3ejZ3Oj/xJ331nv524kfJSUgICDe4OTf4eXf4OHU////sn//32D//wAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVu8JIAAAAYHRSTlMA/v4j/v7/9///Lbj//xMHFpDLK///Uf9Q//+q/8+Nsf+0DzH///94/1Nq1zv/j3D/apHM//////8m/1Ba/2hzi/+F////UJP/9v8pKH2A/wb/CAEAAAAAAAAAAAAAAABUHATOAAAD+ElEQVR42u2aZ3vaMBSF0Y1BKXFtZhJqCBBmIHvvvbvb//9f6r2gqS1d4aetz5cklpLzWjoakchkUqVKlSpVqlSpUqVK9ZdrbS1Z/44kdRIF2JOkvQRsV523XpN02Z3wc+3HzAAWpF0LRDK1av6wKy3MEEDaMb7uWADO9zMFMLJnN4DZBHoaZwygu+46ALsWy4wB9jqSq85eAgCTSgFSgP8GQBm8TAd4GRRm4T+g9HU6wCvQgfjXb1Mg5P1UEUJoWxHrn6eUvCmgebH+QEiCBBH8hRJE8jcIymL8C9H8dQIoJOpvtIEIglJkf52ghO+/SEkMwSL6BEQhDgCh2BNSMVYD6E1QxE4giSnkJmhDXABo4yaAxBbqUBxAfADAXJopAwApYS4CDP4EcVEqsjQA4khUmRpAbwI1kVlYwHwc7IF6q1udbljttupC+iCwDrZyuipTQgEVo6QnYBwEIlA17Ku9w0kAw//0JtA6VMAgPNBtWpS0JnrBJLshpIY/EBd97V3Pmap1N8IAXavkMFdHT6E/g9WcrUoYoOaUVNFT6M+ga5OrB/3rbkENfUX0ReDCyHkl7GOT1XoWwQVyCv17EeM9Hw5Nm1AITnO57sNE26DsSoKboVYoAvv7/mFoDBH0PUFoKfSSBs/bR+90HW0/g5dP/AXRBQAw09irHGzoj8A0d3SsF9GNg0rPVxELwF6K5HlT3ogY9vt3lvtdv//dS75VT8abCKx5aN6RR3Df/2Crfx/214UG8EVvUZCXAn/Y8jp2O8Drdbfakmz83md+/2WwABwC2TfPDC3/oW+mkh1/CwCWcfw9AjmQ8v3h9vZwP/BIDvhzE5TBlWwoygmJVdEV12mFAj7F2o15GnPMhmoTAQCa/AHgA+CIQRMHoImQQC4AYE3BChbACmMEAQsAVIwe4AFgmwtG7P5hgBHCGIj5DzIgjIMxHsB41hlESWGZxz9MUE4aQOFdCVlOyXi7QMUEUHgBmE5oeKfCMR7AmHstYgHI8q5G3jAYsRwUQnHEuy9ccXc0BbbD6hHfcpxRTYKmwnRWap6OKOZ6ssJ+YKksl1V7UmA8rVfLyzg3F3lI7KSa6cAa+8oo7rWZkJvLfJybUyH31/mo85Gw+/PIt+fC7u8L0T4/IOyjLI+N7J8JKM02HoXYq09ZQ28jADUrPX0TALCVtUV/F0bIUqfOlgCARtbT10kGAOqr0BAMYDeEsVGw1jtKg4UNkV3gqHR+da2129r11XkpXCaiCz5qIf/1OVfrIQLtE663bXPpt9k8mfPpZNOPdmk/RXW33vRW0yEa2ubZ3ITONjU9JiXtdt3/FBkgvjIJEyCHICF3BoyMeCVimirVv6lf/0VYNeIp8hYAAAAASUVORK5CYII=
geist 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
kosmo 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
lumi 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
flocke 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
gluecki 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
amor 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
eiko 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
krabbi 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
kuerbi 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
PETS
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
