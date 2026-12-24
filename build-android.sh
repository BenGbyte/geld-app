#!/bin/bash
set -e
mkdir -p www && cp index.html www/index.html
npm install
npx cap add android
# Name unter dem App-Symbol. Die App-Kennung (de.geld.app) bleibt gleich, sonst waeren alle Daten weg.
sed -i 's#<string name="app_name">[^<]*</string>#<string name="app_name">Pocket</string>#; s#<string name="title_activity_main">[^<]*</string>#<string name="title_activity_main">Pocket</string>#' android/app/src/main/res/values/strings.xml
grep -q '>Pocket<' android/app/src/main/res/values/strings.xml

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
    registerPlugin(BackupPlugin.class);
    super.onCreate(savedInstanceState);
    if (Build.VERSION.SDK_INT >= 28) {
      getWindow().getAttributes().layoutInDisplayCutoutMode =
          WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
    }
    hideBars();
    // Tastatur: im Vollbild verkleinert Android die Seite nicht immer - die Hoehe geht deshalb an die Webseite (window.__kb)
    try {
      androidx.core.view.ViewCompat.setOnApplyWindowInsetsListener(getWindow().getDecorView(), (v, in) -> {
        int kb = in.isVisible(WindowInsetsCompat.Type.ime()) ? in.getInsets(WindowInsetsCompat.Type.ime()).bottom : 0;
        if (kb != lastKb) {
          lastKb = kb;
          final int dp = Math.round(kb / getResources().getDisplayMetrics().density);
          try {
            getBridge().getWebView().post(() -> getBridge().getWebView().evaluateJavascript("window.__kb&&window.__kb(" + dp + ")", null));
          } catch (Exception ignored) {}
        }
        return androidx.core.view.ViewCompat.onApplyWindowInsets(v, in);
      });
    } catch (Throwable ignored) {}
  }

  private int lastKb = 0;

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
    final String title = call.getString("title", "Pocket entsperren");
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
  static final int NAT = 27;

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

# App-Symbol: Capacitor-Standardsymbol entfernen. Für Android vor Version 8 ein fertiges Bild, sonst Vektoren (siehe unten).
R=android/app/src/main/res
find "$R" -name 'ic_launcher.png' -delete
find "$R" -name 'ic_launcher_round.png' -delete
mkdir -p "$R/mipmap-xxxhdpi" "$R/mipmap-anydpi-v26"
base64 -d > "$R/mipmap-xxxhdpi/ic_launcher.png" <<'LEG'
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
LEG
cp "$R/mipmap-xxxhdpi/ic_launcher.png" "$R/mipmap-xxxhdpi/ic_launcher_round.png"

cat > android/app/src/main/java/de/geld/app/AppIconPlugin.java <<'JAVA'
package de.geld.app;

import android.content.ComponentName;
import android.content.pm.PackageManager;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

/* v45: wählbares App-Symbol – genau ein Alias ist aktiv, alle anderen aus */
@CapacitorPlugin(name = "AppIcon")
public class AppIconPlugin extends Plugin {
  static final String[] IDS = {/*IDS*/};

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
      /* nur abschalten, was wirklich an ist – bei so vielen Symbolen geht das viel schneller. „eur_std“ ist ab Werk an. */
      for (String x : IDS) {
        if (x.equals(id)) continue;
        int st = pm.getComponentEnabledSetting(cn(x));
        if (st == PackageManager.COMPONENT_ENABLED_STATE_ENABLED || ("eur_std".equals(x) && st != PackageManager.COMPONENT_ENABLED_STATE_DISABLED))
          pm.setComponentEnabledSetting(cn(x), PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP);
      }
      JSObject o = new JSObject();
      o.put("id", id);
      call.resolve(o);
    } catch (Exception e) {
      call.reject(String.valueOf(e.getMessage()));
    }
  }
}
JAVA

# App-Symbol: Alle Symbole stammen aus derselben Beschreibung wie die Vorschau in der App (Block ICOSPEC in index.html).
# Daraus entstehen scharfe Vektor-Bilder für jede Kombination aus Motiv, Farbe, Stil und hell/dunkel.
cat > ico-gen.js <<'JSGEN'
const fs=require('fs'),h=fs.readFileSync('www/index.html','utf8'),cut=(a,b)=>{const i=h.indexOf(a),j=h.indexOf(b,i);if(i<0||j<0)throw new Error('Block '+a+' fehlt in index.html');return h.slice(i,j)};
const X=new Function(cut('/*ICOGL>*/','/*<ICOGL*/')+'\n'+cut('/*ICOSPEC>*/','/*<ICOSPEC*/')+'\nreturn{icoSpec,icoId,icoP,ICC,ICY,ICO0}')();
const R='android/app/src/main/res',NS='xmlns:android="http://schemas.android.com/apk/res/android"',H='<?xml version="1.0" encoding="utf-8"?>\n';
for(const d of['drawable','mipmap','mipmap-anydpi-v26'])fs.mkdirSync(R+'/'+d,{recursive:true});
const hx=n=>Math.max(0,Math.min(255,Math.round(n))).toString(16).padStart(2,'0').toUpperCase(),col=c=>{const m=/^rgba?\(([^)]+)\)$/.exec(c);if(m){const v=m[1].split(',').map(Number);return'#'+hx((v[3]==null?1:v[3])*255)+hx(v[0])+hx(v[1])+hx(v[2])}
 let s=c.slice(1);if(s.length==3)s=[...s].map(x=>x+x).join('');return('#'+(s.length==8?s.slice(6)+s.slice(0,6):'FF'+s)).toUpperCase()};
const lay=l=>{let A='',G='';const pa=(n,v)=>{if(typeof v=='string')A+=` android:${n}="${col(v)}"`;else G+=`<aapt:attr name="android:${n}"><gradient android:type="linear" android:startX="${v.x1}" android:startY="${v.y1}" android:endX="${v.x2}" android:endY="${v.y2}">${v.st.map(s=>`<item android:offset="${s[0]}" android:color="${col(s[1])}"/>`).join('')}</gradient></aapt:attr>`};
 if(l.f)pa('fillColor',l.f);if(l.s){pa('strokeColor',l.s);A+=` android:strokeWidth="${l.w}" android:strokeLineJoin="round"`}if(l.o!=null)A+=(l.f?` android:fillAlpha="${l.o}"`:'')+(l.s?` android:strokeAlpha="${l.o}"`:'');if(l.e)A+=' android:fillType="evenOdd"';
 const P=`<path android:pathData="${l.d}"${A}`+(G?`>${G}</path>`:'/>');return l.x||l.y?`<group android:translateX="${l.x||0}" android:translateY="${l.y||0}">${P}</group>`:P};
const vec=b=>H+`<vector ${NS} xmlns:aapt="http://schemas.android.com/aapt" android:width="108dp" android:height="108dp" android:viewportWidth="288" android:viewportHeight="288">${b}</vector>\n`;
const ids=[],bgs=new Set(),add=(a,c,y,m,nm)=>{const id=nm||X.icoId(a,c,y,m);if(ids.includes(id))return;ids.push(id);const S=X.icoSpec(a,c,y,m),bg=`icobg_${c}_${y}_${m}`;
 if(!bgs.has(bg)){bgs.add(bg);fs.writeFileSync(`${R}/drawable/${bg}.xml`,vec(lay({d:'M0 0H288V288H0Z',f:S.bg})+S.G.map(lay).join('')))}
 fs.writeFileSync(`${R}/drawable/ico_${id}_fg.xml`,vec(`<group android:pivotX="144" android:pivotY="144" android:scaleX="${S.k}" android:scaleY="${S.k}">${S.F.map(lay).join('')}</group>`));
 const ad=H+`<adaptive-icon ${NS}>\n    <background android:drawable="@drawable/${bg}"/>\n    <foreground android:drawable="@drawable/ico_${id}_fg"/>\n</adaptive-icon>\n`;
 if(id=='eur_std'){fs.writeFileSync(`${R}/mipmap-anydpi-v26/ic_launcher.xml`,ad);fs.writeFileSync(`${R}/mipmap-anydpi-v26/ic_launcher_round.xml`,ad)}
 else{fs.writeFileSync(`${R}/mipmap-anydpi-v26/ico_${id}.xml`,ad);fs.writeFileSync(`${R}/mipmap/ico_${id}.xml`,H+`<layer-list ${NS}>\n    <item android:drawable="@drawable/${bg}"/>\n    <item android:drawable="@drawable/ico_${id}_fg"/>\n</layer-list>\n`)}};
for(const a of['eur','usd','coin','wal'])for(const c in X.ICC)for(const y in X.ICY)for(const m of'ld')add(a,c,y,m);
/* „wal_b_k_l“ war bis Version 58 ein eigener Name; heute ist dieses Bild das Symbol ab Werk („eur_std“). Der Name bleibt bestehen. */
add('wal','b','k','l','wal_b_k_l');
/* Pfund und Yen gibt es in der Auswahl nicht mehr – wer sie eingestellt hat, behält sein Symbol. Diese Namen dürfen nie verschwinden, sonst fehlt die App auf dem Startbildschirm. */
for(const a of['gbp','jpy'])for(const k in X.ICO0)for(const m of'ld')add(a,...X.ICO0[k],m);
for(const o of['eur','usd','gbp','jpy'].flatMap(a=>['std','neon','gold','mint'].flatMap(k=>['l','d'].map(m=>a+'_'+k+'_'+m))).map(i=>i=='eur_std_l'?'eur_std':i))if(!ids.includes(o))throw new Error('altes Symbol fehlt: '+o);
fs.writeFileSync('ico-ids.json',JSON.stringify(ids));
/* Liste der erlaubten Symbole ins Java-Plugin eintragen */
const J='android/app/src/main/java/de/geld/app/AppIconPlugin.java';fs.writeFileSync(J,fs.readFileSync(J,'utf8').replace('/*IDS*/',ids.map(i=>`"${i}"`).join(',')));
console.log(ids.length+' App-Symbole erzeugt');
JSGEN
node ico-gen.js

# v44: Start-Eintrag über Aliase – Standard-Symbol aktiv, die anderen aus
python3 - <<'PY'
import re
p='android/app/src/main/AndroidManifest.xml'
s=open(p,encoding='utf-8').read()
import json
IDS=json.load(open('ico-ids.json'))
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

# v58: Sicherung in einen frei gewählten Ordner – von Hand und automatisch, auch bei geschlossener App.
# Die App legt den aktuellen Stand und die nächsten Termine hier ab; ein Android-Wecker schreibt die Datei zum Termin.
cat > android/app/src/main/java/de/geld/app/BackupJob.java <<'JAVA'
package de.geld.app;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.UriPermission;
import android.content.ContentValues;
import android.database.Cursor;
import android.media.MediaScannerConnection;
import android.net.Uri;
import android.os.Build;
import android.os.Environment;
import android.provider.DocumentsContract;
import android.provider.MediaStore;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import org.json.JSONArray;
import org.json.JSONObject;

public class BackupJob {
  static final Object LOCK = new Object();

  static SharedPreferences p(Context c) { return c.getSharedPreferences("geld_backup", Context.MODE_PRIVATE); }

  static File snap(Context c) { return new File(c.getFilesDir(), "backup-stand.json"); }

  /* erst vollständig in eine zweite Datei schreiben, dann tauschen – so ist der Stand nie halb */
  static void put(Context c, String data) throws Exception {
    File f = snap(c), n = new File(f.getPath() + ".neu");
    FileOutputStream o = new FileOutputStream(n);
    try { o.write(data.getBytes("UTF-8")); } finally { o.close(); }
    if (!n.renameTo(f)) { f.delete(); if (!n.renameTo(f)) throw new Exception("Stand nicht gespeichert"); }
  }

  static byte[] read(File f) throws Exception {
    InputStream in = new FileInputStream(f);
    try {
      ByteArrayOutputStream b = new ByteArrayOutputStream();
      byte[] buf = new byte[16384];
      int n;
      while ((n = in.read(buf)) > 0) b.write(buf, 0, n);
      return b.toByteArray();
    } finally { in.close(); }
  }

  static boolean allowed(Context c, Uri t) {
    for (UriPermission q : c.getContentResolver().getPersistedUriPermissions()) if (q.isWritePermission() && q.getUri().equals(t)) return true;
    return false;
  }

  /* lesbarer Ordnername, z. B. „Backups/Pocket“ oder „SD-Karte/Pocket“ */
  static String label(Context c, Uri t) {
    String id = DocumentsContract.getTreeDocumentId(t);
    if ("com.android.externalstorage.documents".equals(t.getAuthority())) {
      int i = id.indexOf(':');
      String vol = i < 0 ? id : id.substring(0, i), path = i < 0 ? "" : id.substring(i + 1);
      String v = "primary".equals(vol) ? "" : "home".equals(vol) ? "Dokumente" : "SD-Karte";
      return v.isEmpty() ? (path.isEmpty() ? "Interner Speicher" : path) : path.isEmpty() ? v : v + "/" + path;
    }
    Cursor q = null;
    try {
      q = c.getContentResolver().query(DocumentsContract.buildDocumentUriUsingTree(t, id), new String[] { DocumentsContract.Document.COLUMN_DISPLAY_NAME }, null, null, null);
      if (q != null && q.moveToFirst()) return q.getString(0);
    } catch (Exception ignored) {
    } finally { if (q != null) q.close(); }
    return "Eigener Ordner";
  }

  /* schreibt in den gewählten Ordner; ist er weg, in Dokumente/Pocket. Ergebnis: [Ordner, "1" wenn ausgewichen] */
  static String[] write(Context c, String name, byte[] data) throws Exception {
    String tree = p(c).getString("tree", "");
    boolean fb = false;
    if (!tree.isEmpty()) {
      Uri made = null;
      try {
        Uri t = Uri.parse(tree);
        if (!allowed(c, t)) throw new Exception("keine Erlaubnis");
        ContentResolver r = c.getContentResolver();
        Uri dir = DocumentsContract.buildDocumentUriUsingTree(t, DocumentsContract.getTreeDocumentId(t));
        made = DocumentsContract.createDocument(r, dir, "application/json", name);
        if (made == null) throw new Exception("Datei nicht angelegt");
        OutputStream o = r.openOutputStream(made);
        if (o == null) throw new Exception("kein Schreibzugriff");
        try { o.write(data); } finally { o.close(); }
        return new String[] { p(c).getString("label", ""), "" };
      } catch (Exception e) {
        if (made != null) try { DocumentsContract.deleteDocument(c.getContentResolver(), made); } catch (Exception ignored) {}
        fb = true;
      }
    }
    docs(c, name, data);
    return new String[] { "Dokumente/Pocket", fb ? "1" : "" };
  }

  static File dir() { return new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS), "Pocket"); }

  /* Dokumente/Pocket – der Ordner wird angelegt, falls er fehlt. Ab Android 10 über die Medienverwaltung: Sie legt ihn selbst an und jede Datei-App sieht ihn sofort.
     Klappt das nicht (oder auf älteren Geräten), wird direkt geschrieben. */
  static void docs(Context c, String name, byte[] data) throws Exception {
    if (Build.VERSION.SDK_INT >= 29) {
      ContentResolver r = c.getContentResolver();
      Uri u = null;
      try {
        ContentValues v = new ContentValues();
        v.put(MediaStore.MediaColumns.DISPLAY_NAME, name);
        v.put(MediaStore.MediaColumns.MIME_TYPE, "application/json");
        v.put("relative_path", Environment.DIRECTORY_DOCUMENTS + "/Pocket/");
        v.put("is_pending", 1);
        u = r.insert(MediaStore.Files.getContentUri("external"), v);
        if (u == null) throw new Exception("kein Eintrag");
        OutputStream o = r.openOutputStream(u);
        if (o == null) throw new Exception("kein Schreibzugriff");
        try { o.write(data); } finally { o.close(); }
        ContentValues z = new ContentValues();
        z.put("is_pending", 0);
        r.update(u, z, null, null);
        return;
      } catch (Exception e) {
        if (u != null) try { r.delete(u, null, null); } catch (Exception ignored) {}
      }
    }
    File d = dir();
    if (!d.isDirectory() && !d.mkdirs() && !d.isDirectory()) throw new Exception("Ordner Dokumente/Pocket nicht möglich");
    File f = new File(d, name);
    FileOutputStream o = new FileOutputStream(f);
    try { o.write(data); } finally { o.close(); }
    try { MediaScannerConnection.scanFile(c, new String[] { f.getPath() }, null, null); } catch (Exception ignored) {}
  }

  static void note(Context c, long t, boolean ok, String f, boolean fb) {
    try {
      JSONArray a = new JSONArray(p(c).getString("runs", "[]")), n = new JSONArray();
      for (int i = Math.max(0, a.length() - 30); i < a.length(); i++) n.put(a.get(i));
      n.put(new JSONObject().put("t", t).put("ok", ok).put("f", f).put("fb", fb));
      p(c).edit().putString("runs", n.toString()).commit();
    } catch (Exception ignored) {}
  }

  /* fälligen Termin erledigen (höchstens einmal, auch wenn mehrere verpasst wurden) und den nächsten Wecker stellen */
  static void tick(Context c) {
    synchronized (LOCK) {
      SharedPreferences s = p(c);
      if (!s.getBoolean("on", false)) { arm(c, 0); return; }
      long now = System.currentTimeMillis(), last = s.getLong("last", 0), due = 0;
      try {
        JSONArray a = new JSONArray(s.getString("due", "[]"));
        for (int i = 0; i < a.length(); i++) { long x = a.getLong(i); if (x <= now && x > last) due = x; }
      } catch (Exception ignored) {}
      if (due > 0) {
        try {
          String name = "geld-backup-" + new SimpleDateFormat("yyyy-MM-dd_HH-mm", Locale.US).format(new Date(now)) + "_auto.json";
          String[] r = write(c, name, read(snap(c)));
          note(c, now, true, r[0], !r[1].isEmpty());
          s.edit().putLong("last", now).putInt("tries", 0).commit();
        } catch (Exception e) {
          int n = s.getInt("tries", 0) + 1;
          if (n < 4) { s.edit().putInt("tries", n).commit(); arm(c, now + 30 * 60000L); return; }
          note(c, now, false, "", false);
          s.edit().putLong("last", now).putInt("tries", 0).commit();
        }
      }
      arm(c, 0);
    }
  }

  static void arm(Context c, long at) {
    AlarmManager m = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
    if (m == null) return;
    int fl = PendingIntent.FLAG_UPDATE_CURRENT | (Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0);
    PendingIntent i = PendingIntent.getBroadcast(c, 5801, new Intent(c, BackupReceiver.class).setAction("de.geld.app.BACKUP"), fl);
    m.cancel(i);
    SharedPreferences s = p(c);
    if (!s.getBoolean("on", false)) return;
    long now = System.currentTimeMillis();
    if (at == 0) {
      try {
        JSONArray a = new JSONArray(s.getString("due", "[]"));
        for (int k = 0; k < a.length(); k++) { long x = a.getLong(k); if (x > now && (at == 0 || x < at)) at = x; }
      } catch (Exception ignored) {}
    }
    if (at == 0) return;
    /* ungefähr zur gewählten Zeit – braucht keine Sondererlaubnis und weckt auch im Energiesparmodus */
    if (Build.VERSION.SDK_INT >= 23) m.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, i);
    else m.set(AlarmManager.RTC_WAKEUP, at, i);
  }
}
JAVA
cat > android/app/src/main/java/de/geld/app/BackupReceiver.java <<'JAVA'
package de.geld.app;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/* Wecker, Neustart des Handys oder App-Update: Fälliges sichern, nächsten Wecker stellen */
public class BackupReceiver extends BroadcastReceiver {
  @Override
  public void onReceive(final Context c, Intent i) {
    final BroadcastReceiver.PendingResult r = goAsync();
    final Context a = c.getApplicationContext();
    new Thread(() -> {
      try { BackupJob.tick(a); } catch (Throwable ignored) {} finally { r.finish(); }
    }).start();
  }
}
JAVA
cat > android/app/src/main/java/de/geld/app/BackupPlugin.java <<'JAVA'
package de.geld.app;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.PowerManager;
import androidx.activity.result.ActivityResult;
import com.getcapacitor.JSArray;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.ActivityCallback;
import com.getcapacitor.annotation.CapacitorPlugin;

@CapacitorPlugin(name = "Backup")
public class BackupPlugin extends Plugin {
  private JSObject folder() {
    Context c = getContext();
    String t = BackupJob.p(c).getString("tree", "");
    JSObject o = new JSObject();
    o.put("folder", t.isEmpty() ? "" : BackupJob.p(c).getString("label", ""));
    o.put("lost", !t.isEmpty() && !BackupJob.allowed(c, Uri.parse(t)));
    return o;
  }

  @PluginMethod
  public void info(PluginCall call) { call.resolve(folder()); }

  /* Ordner auswählen – Android zeigt seine eigene Ordnerauswahl und merkt sich die Erlaubnis dauerhaft */
  @PluginMethod
  public void pick(PluginCall call) {
    try {
      Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
      /* den eigenen Ordner gleich anbieten – fehlt er, wird er vorher angelegt */
      try {
        BackupJob.dir().mkdirs();
        if (BackupJob.dir().isDirectory()) i.putExtra("android.provider.extra.INITIAL_URI", android.provider.DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", "primary:Documents/Pocket"));
      } catch (Exception ignored) {}
      i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
      startActivityForResult(call, i, "picked");
    } catch (Exception e) {
      call.reject(String.valueOf(e.getMessage()));
    }
  }

  @ActivityCallback
  private void picked(PluginCall call, ActivityResult r) {
    if (call == null) return;
    Uri u = r.getResultCode() == Activity.RESULT_OK && r.getData() != null ? r.getData().getData() : null;
    if (u == null) { call.reject("cancel"); return; }
    try {
      Context c = getContext();
      int f = Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION;
      String old = BackupJob.p(c).getString("tree", "");
      c.getContentResolver().takePersistableUriPermission(u, f);
      BackupJob.p(c).edit().putString("tree", u.toString()).putString("label", BackupJob.label(c, u)).commit();
      if (!old.isEmpty() && !old.equals(u.toString())) try { c.getContentResolver().releasePersistableUriPermission(Uri.parse(old), f); } catch (Exception ignored) {}
      call.resolve(folder());
    } catch (Exception e) {
      call.reject(String.valueOf(e.getMessage()));
    }
  }

  @PluginMethod
  public void save(final PluginCall call) {
    final String name = call.getString("name", "geld-backup.json"), data = call.getString("data", "");
    new Thread(() -> {
      try {
        if (data == null || data.isEmpty()) throw new Exception("leer");
        String[] r = BackupJob.write(getContext(), name, data.getBytes("UTF-8"));
        JSObject o = new JSObject();
        o.put("folder", r[0]);
        o.put("fb", !r[1].isEmpty());
        call.resolve(o);
      } catch (Exception e) {
        call.reject(String.valueOf(e.getMessage()));
      }
    }).start();
  }

  @PluginMethod
  public void sync(final PluginCall call) {
    final boolean on = Boolean.TRUE.equals(call.getBoolean("on", false));
    final String data = call.getString("data", ""), due = call.getString("due", "[]");
    long l = 0;
    try { l = Long.parseLong(call.getString("last", "0")); } catch (Exception ignored) {}
    final long last = l;
    new Thread(() -> {
      Context c = getContext();
      try {
        synchronized (BackupJob.LOCK) {
          if (on) {
            if (data != null && !data.isEmpty()) BackupJob.put(c, data);
            BackupJob.p(c).edit().putBoolean("on", true).putString("due", due).putLong("last", Math.max(last, BackupJob.p(c).getLong("last", 0))).commit();
          } else {
            BackupJob.p(c).edit().putBoolean("on", false).putString("due", "[]").putInt("tries", 0).commit();
            BackupJob.snap(c).delete();
          }
          BackupJob.arm(c, 0);
        }
        call.resolve();
      } catch (Exception e) {
        call.reject(String.valueOf(e.getMessage()));
      }
    }).start();
  }

  /* was seit dem letzten Öffnen im Hintergrund gesichert wurde */
  @PluginMethod
  public void state(PluginCall call) {
    JSObject o = new JSObject();
    try { o.put("runs", new JSArray(BackupJob.p(getContext()).getString("runs", "[]"))); } catch (Exception e) { o.put("runs", new JSArray()); }
    call.resolve(o);
  }

  /* Darf die App im Hintergrund arbeiten? (Akku-Optimierung) */
  @PluginMethod
  public void battery(PluginCall call) {
    Context c = getContext();
    JSObject o = new JSObject();
    boolean ok = true;
    try {
      PowerManager m = (PowerManager) c.getSystemService(Context.POWER_SERVICE);
      if (Build.VERSION.SDK_INT >= 23 && m != null) ok = m.isIgnoringBatteryOptimizations(c.getPackageName());
    } catch (Exception ignored) {}
    o.put("ok", ok);
    o.put("brand", String.valueOf(Build.MANUFACTURER) + " " + String.valueOf(Build.BRAND));
    call.resolve(o);
  }

  private boolean open(Intent i) {
    try {
      i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
      getContext().startActivity(i);
      return true;
    } catch (Exception e) {
      return false;
    }
  }

  private boolean details() { return open(new Intent("android.settings.APPLICATION_DETAILS_SETTINGS", Uri.parse("package:" + getContext().getPackageName()))); }

  /* erst die direkte Nachfrage von Android, sonst die Liste, sonst die App-Seite */
  @PluginMethod
  public void batteryOff(PluginCall call) {
    if (open(new Intent("android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS", Uri.parse("package:" + getContext().getPackageName())))
      || open(new Intent("android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS")) || details()) call.resolve();
    else call.reject("nicht gefunden");
  }

  /* „App-Start“ bzw. Autostart: je nach Hersteller eine andere Seite – gibt es keine davon, die App-Seite */
  @PluginMethod
  public void autostart(PluginCall call) {
    String[][] l = {
      { "com.hihonor.systemmanager", "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity" },
      { "com.hihonor.systemmanager", "com.hihonor.systemmanager.appcontrol.activity.StartupAppControlActivity" },
      { "com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity" },
      { "com.huawei.systemmanager", "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity" },
      { "com.huawei.systemmanager", "com.huawei.systemmanager.optimize.process.ProtectActivity" },
      { "com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity" },
      { "com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity" },
      { "com.oplus.safecenter", "com.oplus.safecenter.permission.startup.StartupAppListActivity" },
      { "com.oneplus.security", "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity" },
      { "com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity" }
    };
    for (String[] x : l) if (open(new Intent().setComponent(new ComponentName(x[0], x[1])))) { call.resolve(); return; }
    if (details()) call.resolve(); else call.reject("nicht gefunden");
  }

  @PluginMethod
  public void appInfo(PluginCall call) { if (details()) call.resolve(); else call.reject("nicht gefunden"); }

  @PluginMethod
  public void ack(PluginCall call) {
    BackupJob.p(getContext()).edit().putString("runs", "[]").commit();
    call.resolve();
  }
}
JAVA
python3 - <<'PY'
p='android/app/src/main/AndroidManifest.xml'
s=open(p,encoding='utf-8').read()
if 'BackupReceiver' not in s:
    assert s.count('</application>')==1
    s=s.replace('</application>',"""        <receiver android:name=".BackupReceiver" android:exported="false">
            <intent-filter>
                <action android:name="android.intent.action.BOOT_COMPLETED" />
                <action android:name="android.intent.action.MY_PACKAGE_REPLACED" />
            </intent-filter>
        </receiver>
    </application>""")
open(p,'w',encoding='utf-8').write(s)
print('Automatische Sicherung im Manifest angemeldet')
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
        .putString("mg", call.getString("mg", "[0,0,0,0]"))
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
        // Felder: Samsung nennt sie, sonst hilft der Widget-Typ GWcr (Spalten, Zeilen beim Hinzufügen)
        try {
          android.os.Bundle b = m.getAppWidgetOptions(id);
          x.put("cs", b == null ? 0 : b.getInt("semAppWidgetColumnSpan", 0));
          x.put("rs", b == null ? 0 : b.getInt("semAppWidgetRowSpan", 0));
        } catch (Exception ignored) {}
        String n = k.getSimpleName();
        if (n.length() == 4 && n.startsWith("GW")) {
          x.put("pc", n.charAt(2) - '0');
          x.put("pr", n.charAt(3) - '0');
        }
        a.put(x);
      }
      o.put("list", a);
    } catch (Exception e) {
      o.put("list", new JSONArray());
    }
    try { o.put("dev", dev()); } catch (Exception ignored) {}
    call.resolve(o);
  }

  // Angaben zum Handy, damit die Vorschau in der App das Raster des Startbildschirms gut trifft
  private JSObject dev() {
    JSObject d = new JSObject();
    d.put("man", String.valueOf(Build.MANUFACTURER));
    try {
      android.content.Intent i = new android.content.Intent(android.content.Intent.ACTION_MAIN).addCategory(android.content.Intent.CATEGORY_HOME);
      android.content.pm.ResolveInfo r = getContext().getPackageManager().resolveActivity(i, android.content.pm.PackageManager.MATCH_DEFAULT_ONLY);
      if (r != null && r.activityInfo != null) d.put("la", r.activityInfo.packageName);
    } catch (Exception ignored) {}
    d.put("st", bar("status_bar_height"));
    d.put("nb", bar("navigation_bar_height"));
    return d;
  }

  private int bar(String n) {
    try {
      android.content.res.Resources r = getContext().getResources();
      int id = r.getIdentifier(n, "dimen", "android");
      return id == 0 ? 0 : Math.round(r.getDimensionPixelSize(id) / r.getDisplayMetrics().density);
    } catch (Exception e) {
      return 0;
    }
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
  // Tierchen: Anteil an der kuerzeren Seite des Widgets (klein/mittel/gross) - waechst mit dem Widget mit, wie WPF in der index.html
  static final float[] PF = {0.42f, 0.68f, 1f};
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

  static int[] mgOf(String s) {
    int[] m = new int[4];
    try {
      JSONArray a = new JSONArray(s);
      for (int i = 0; i < 4; i++) m[i] = Math.max(0, Math.min(600, a.optInt(i, 0)));
    } catch (Exception ignored) {}
    return m;
  }

  // mindestens 40 dp bleiben sichtbar
  static void fitMg(int[] m, int i, int len) {
    int s = m[i] + m[i + 2], x = Math.max(0, len - 40);
    if (s <= x) return;
    m[i] = m[i] * x / s;
    m[i + 2] = m[i + 2] * x / s;
  }

  static int sz(String s) { return "x".equals(s) ? 3 : "l".equals(s) ? 2 : "m".equals(s) ? 1 : 0; }

  // Platzbedarf {Hauptrichtung, Höhe bei nebeneinander} – identisch mit wNeed() in der index.html
  static int[] need(JSONObject it, boolean hz) {
    if (it.optBoolean("b", false)) return hz ? new int[] {56, 32} : new int[] {36, 0};
    int z = sz(it.optString("sz", "s"));
    if (it.optBoolean("x", false)) return hz ? new int[] {BHW[z], BHN[z]} : new int[] {BVH[z], 0};
    z = Math.min(z, 2);
    if (it.optBoolean("p", false)) return new int[] {24, hz ? 24 : 0};
    int vh = VH[z] - (it.optBoolean("nl", false) ? 14 : 0);
    return hz ? new int[] {HW[z], vh} : new int[] {vh, 0};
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
      int px = Math.min(900, Math.round(dp * ctx.getResources().getDisplayMetrics().density));
      return Bitmap.createScaledBitmap(src, px, px, true);
    } catch (Exception e) { return null; }
  }

  static Bitmap bubBmp(Context ctx, int wdp, int hdp, double[] n, String[] t, boolean glass, String md, boolean ol, JSONArray la) {
    float d = Math.min(ctx.getResources().getDisplayMetrics().density, 2.5f);
    int W = Math.max(1, Math.round(wdp * d)), H = Math.max(1, Math.round(hdp * d));
    Bitmap bm = Bitmap.createBitmap(W, H, Bitmap.Config.ARGB_8888);
    Canvas c = new Canvas(bm);
    int[] ord = new int[3];
    float[][] L = bubLay(wdp, hdp, n, ord, md);
    int[] col = {0xFF2FB45A, 0xFFFF5B5B, 0xFF9B6BFF};
    String[] lab = la != null && la.length() == 3 ? new String[] {la.optString(0), la.optString(1), la.optString(2)} : new String[] {"Einnahmen", "Ausgaben", "Zur\u00fcckgelegt"};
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

  // Platz fuers Tierchen: was nach allen anderen Elementen uebrig bleibt - gleich wie wgFit() in der index.html
  static int petMax(JSONArray a, int w, int h) {
    boolean hz = h < 120;
    int gap = hz ? 6 : 4, aw = w - 20, ah = h - 20, av = hz ? aw : ah, oth = 0, on = 0;
    for (int i = 0; i < a.length(); i++) {
      JSONObject it = a.optJSONObject(i);
      if (it == null || it.optBoolean("p", false)) continue;
      int[] nd = need(it, hz);
      if (hz && nd[1] > ah) continue;
      int add = nd[0] + (on > 0 ? gap : 0);
      if (oth + add <= av) { oth += add; on++; }
    }
    return av - oth - (on > 0 ? gap : 0);
  }

  static int petSize(JSONObject it, int pm, int w, int h) {
    int aw = w - 20, ah = h - 20;
    int t = Math.round(Math.min(aw, ah) * PF[Math.min(2, sz(it.optString("sz", "m")))]);
    return Math.max(24, Math.min(Math.min(t, pm), Math.min(aw, ah)));
  }

  static int fitCount(JSONArray a, int w, int h) {
    boolean hz = h < 120;
    int gap = hz ? 6 : 4, aw = w - 20, ah = h - 20, used = 0, cnt = 0, pm = petMax(a, w, h);
    for (int i = 0; i < a.length(); i++) {
      JSONObject it = a.optJSONObject(i);
      if (it == null) continue;
      int[] nd = need(it, hz);
      if (it.optBoolean("p", false)) {
        if (pm < 24) continue;
        int q = petSize(it, pm, w, h);
        nd = hz ? new int[] {q, q} : new int[] {q, 0};
      }
      if (hz && nd[1] > ah) continue;
      int add = nd[0] + (cnt > 0 ? gap : 0);
      if (used + add > (hz ? aw : ah)) continue;
      used += add;
      cnt++;
    }
    return cnt;
  }

  /* Ist genau ein Betrag zu sehen (Knöpfe, Blasen und weitere Beträge ausgeschlossen)? */
  static boolean single(JSONArray a, int w, int h) {
    int n = 0, aw = w - 20, ah = h - 20, used = 0;
    for (int i = 0; i < a.length(); i++) {
      JSONObject it = a.optJSONObject(i);
      if (it == null || it.optBoolean("p", false)) continue;
      int[] nd = need(it, true);
      if (nd[1] > ah || used + nd[0] > aw) continue;
      if (it.optBoolean("b", false) || it.optBoolean("x", false)) return false;
      used += nd[0] + 6;
      n++;
    }
    return n == 1;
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
    int[] mg = mgOf(p.getString("mg", ""));
    boolean ol = p.getBoolean("ol", false);
    String tm = p.getString("tm", "a");
    String ks = p.getString("ks", "std");
    try {
      JSONObject c = new JSONObject(p.getString("per", "{}")).optJSONObject(String.valueOf(id));
      if (c != null) { items = c.optString("items", items); bg = c.optString("bg", bg); yo = c.optInt("yo", yo); JSONArray mj = c.optJSONArray("mg"); if (mj != null) mg = mgOf(mj.toString()); ol = c.optBoolean("ol", ol); tm = c.optString("tm", tm); ks = c.optString("ks", ks); }
    } catch (Exception ignored) {}
    JSONArray a;
    try { a = new JSONArray(items); } catch (Exception e) { a = new JSONArray(); }
    // Sichtbarer Kasten: füllt die Fläche des Startbildschirms genau aus, per Schieberegler bis zu ±24 dp höher oder tiefer.
    // Nur so weit, wie dabei kein Element verloren geht.
    // Schieberegler yo: Abstand zur Mitte, begrenzt auf den Bereich, in dem alle Elemente sichtbar bleiben – gleich wie wgOffY() in der index.html
    float off = 0;
    // Freier Rand (links, oben, rechts, unten in dp): so breit und hoch, wie das Widget in der App gezogen wurde – gleich wie wgMg() in der index.html
    fitMg(mg, 0, w);
    fitMg(mg, 1, h);
    boolean own = mg[0] + mg[1] + mg[2] + mg[3] > 0;
    if (!own && yo != 0 && Build.VERSION.SDK_INT >= 31) {
      int n0 = fitCount(a, w, h), lo = 0, hi = 0;
      for (int o = -24; o < 0; o++) if (fitCount(a, w, h + o) >= n0) { lo = o; break; }
      for (int o = 24; o > 0; o--) if (fitCount(a, w, h - o) >= n0) { hi = o; break; }
      int df = 0;
      // yo: -100 … 100, Mitte (0) = Standard; links bis ganz hoch, rechts bis ganz tief – gleich wie wgMap() in der index.html
      float s = Math.max(-100, Math.min(100, yo)) / 100f;
      off = s < 0 ? df + s * (df - lo) : df + s * (hi - df);
    }

    RemoteViews v = new RemoteViews(pkg, lay(ctx, R.layout.widget_geld, ol, tm));
    if (own) {
      float dn = ctx.getResources().getDisplayMetrics().density;
      v.setViewPadding(android.R.id.background, Math.round(mg[0] * dn), Math.round(mg[1] * dn), Math.round(mg[2] * dn), Math.round(mg[3] * dn));
      w -= mg[0] + mg[2];
      h -= mg[1] + mg[3];
    } else {
      v.setViewPadding(android.R.id.background, 0, 0, 0, 0);
    }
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
    int gap = hz ? 6 : 4, aw = w - 20, ah = h - 20, used = 0, cnt = 0, pm = petMax(a, w, h);
    int cont = hz ? R.id.w_h : R.id.w_v;
    v.setViewVisibility(R.id.w_h, hz ? View.VISIBLE : View.GONE);
    v.setViewVisibility(R.id.w_v, hz ? View.GONE : View.VISIBLE);
    int vg = "t".equals(va) ? Gravity.TOP : "b".equals(va) ? Gravity.BOTTOM : Gravity.CENTER_VERTICAL;
    v.setInt(R.id.w_v, "setGravity", vg);
    v.setInt(R.id.w_h, "setGravity", vg);

    for (int pass = 0; pass < 2; pass++)
    for (int i = 0; i < a.length(); i++) {
      if (pass == 1 && cnt > 0) break;
      JSONObject it = a.optJSONObject(i);
      if (it == null) continue;
      int[] nd = need(it, hz);
      int pvx = 0;
      if (pass == 1) {
        // nichts hat gepasst: erstes Element so groß wie möglich hineinsetzen
        if (it.optBoolean("x", false)) continue;
        if (it.optBoolean("p", false)) pvx = Math.max(20, Math.min(aw, ah));
        nd = new int[] {0, 0};
      } else if (it.optBoolean("p", false)) {
        if (pm < 24) continue;
        pvx = petSize(it, pm, w, h);
        nd = hz ? new int[] {pvx, pvx} : new int[] {pvx, 0};
      }
      if (hz && nd[1] > ah) continue;
      int add = nd[0] + (cnt > 0 ? gap : 0);
      if (used + add > (hz ? aw : ah)) continue;
      used += add;
      cnt++;
      String u = it.optString("u", "");
      boolean stale = u.length() > 0 && td.compareTo(u) > 0;
      if (it.optBoolean("b", false)) {
        String bt = it.optString("bt", "e");
        int dr = "i".equals(bt) || "h".equals(bt) ? R.drawable.widget_btn_i : "l".equals(bt) ? R.drawable.widget_btn_l : "s".equals(bt) ? R.drawable.widget_btn_s : R.drawable.widget_btn;
        int rc = "i".equals(bt) ? 2 : "l".equals(bt) ? 3 : "s".equals(bt) ? 4 : "h".equals(bt) ? 5 : 1;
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
        ai.setData(Uri.parse("h".equals(bt) ? "geld://shop?add=1" : "geld://add?t=" + bt));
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
        b.setImageViewBitmap(R.id.bimg, bubBmp(ctx, bw, bh, n, tx, it.optBoolean("gl", false), md, ol, it.optJSONArray("la")));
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
        Bitmap pb = petBmp(ctx, p.getString("pet", ""), pvx > 0 ? pvx : 60);
        if (pb == null) continue;
        // steht noch etwas daneben, nimmt es nur seine eigene Breite – der Rest gehört dem Text
        boolean slim = hz && fitCount(a, w, h) > 1 && !"c".equals(it.optString("al", "c"));
        RemoteViews t = new RemoteViews(pkg, slim ? R.layout.widget_pet_w : hz ? R.layout.widget_pet_h : R.layout.widget_pet_v);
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
        int zi = Math.min(2, sz(it.optString("sz", "s"))), il = IT[hz ? 1 : 0][zi];
        // nur ein einzelner Betrag (evtl. mit Tierchen): eine Stufe größer – gleich wie wgUp() in der index.html
        if (hz && single(a, w, h)) il = zi < 2 ? IT[1][zi + 1] : it.optBoolean("nl", false) || h - 20 >= 68 ? R.layout.widget_it_h_f : il;
        RemoteViews t = new RemoteViews(pkg, lay(ctx, il, ol, tm));
        boolean ln = "lent".equals(it.optString("k", ""));
        boolean sh = "shop".equals(it.optString("k", ""));
        Intent ti = new Intent(ctx, MainActivity.class);
        ti.setAction(Intent.ACTION_VIEW);
        ti.setData(Uri.parse(sh ? "geld://shop" : ln ? "geld://lent" : "geld://add?t=e"));
        ti.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        t.setOnClickPendingIntent(R.id.wi, PendingIntent.getActivity(ctx, id * 20 + (sh ? 10 : ln ? 9 : 8), ti,
            PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        int g = grav(it.optString("al", "l"));
        t.setInt(R.id.wl, "setGravity", g);
        t.setInt(R.id.wv, "setGravity", g);
        t.setTextViewText(R.id.wl, it.optString("l", ""));
        t.setViewVisibility(R.id.wl, it.optBoolean("nl", false) ? View.GONE : View.VISIBLE);
        t.setTextViewText(R.id.wv, stale ? it.optString("z", "") : it.optString("v", ""));
        v.addView(cont, t);
      }
    }
    v.setViewVisibility(R.id.w_empty, cnt == 0 ? View.VISIBLE : View.GONE);
    if (cnt == 0 && w < 120) v.setTextViewText(R.id.w_empty, "＋");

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
GW_SIZES="11 21 12 31 22 41 13 32 42 23 43 33 14 24 34 44 51 52 53 54"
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
while read -r pid pb; do [ -z "$pid" ] && continue; printf '%s' "$pb" | base64 -d > "$R/drawable-nodpi/ic_pet_${pid}.png"; done <<'ICP'
klecks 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
maus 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
hamster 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
hase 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
kueken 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
frosch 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
kroete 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
schnecke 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
kaefer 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
biene iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAIXklEQVR42u2dW4wkVRnHf9X3YdZ1FQxoNMZLNNEYfSAQMARlUaPRaASMwqIJKsHgEw8k8q4PhgQxxsujxhgSMUIwxrAL6yJoTJQYRbmoD6zshcUsu8wOs9OX+nio/9FDbXdPd/Wp6u7q+pKTmprqqvOd737Ody6RmVHB/KBWkaBiQMWAClaHAW1d/wlcN2chcPV+AXgqhV/pGNDRdT/QA94G3ANsANvAp/S8kTMe7vufUb0bwE+Bdwiv36TwLQUD2sBZ4FHgChGhrrqbuh8ULHimepvCo6HyIeCQ8O2UzQS1dI2HMOc+4NNAP0ctaOj7nwV+rnp9kxOn8CydD+hL8oZBUyXKGYfIq2uUZvTLyoA1EWAUE7bGPAtperbGPIuEZ2EQFdQT7ojZvwfeL4dX8xre09/7gF/KR/QDm58BcC3wY0/rnMYNZHoel5+KZaJKowHbQBf4IPAXNb6u4hzgmhhhOeBV88zLmlenw6EF/FnE7wrfpdeAxhD72wP2qNGxNGMb+AnwcZmHaxUONgJpQVt1fFKh7xrwAHCTFwTUpAWnJBw2xH8VQqTQEccwOOX9XVfD2yJCDbgX+LIilaZnnrJA0+tn3CMhqEniT47AszdlexbOBK0L2YPA88AxXZ8HntX1A97vz5PUH5J0uvfjGfFr6Bv7gJ+J2WvAw8DnVa+T9ItT+Pl4HxA+6/mEBWYhy7quB208HFO52Htvj5ndZ2YDMztlZp/Qs2ZGXNx716vOnpn9QvU4PC/1cBkHD6XaF6yE/FhrCPHjVDHvamZ20swu8b7xa/1/y8xOm9kNZlY3s8aUuDT03hdVx2l99wHvN5fpmaXwGoazmdkBvdcOyYBQJsjZ6kfUnfcdr1/wrjHwOoWdh4GrgBs0ZNEBdstEDDKYIudUTXXslom7EfiI6rtXz+IUXsNwBtgrs9od05GbmwlqSeWPDJHycZDWhivM7Hwz+5WZ9c3sBTPb52lBQ3WNKg1P+r+k93tmdr+Zvd7MrjSzF0fUPwmeh9XO1qJpgIseNjIMDTht2APcL+k/Iqd5gddR6sgZdseUvn7ntOYCOeP/ALukba8dIvWTwsaMUVkuGtA0s8jMHjaz7hRSlYaB3j0i5/gd3R83s2tU1+1m9rSZPaHr06n72/S7z+m92MzulL0/qvtBRvxiM9s2s/1qbzOEBoToiLUkfSeAN3hjKlnAhZ7/Vth3kf7/InAceKvCx1GwKft+kew7Cie3gLfPGNq6dh0D3uS1e+49YYfIU8C7Mqr2sIaOu9/JpE3ynSx4ATwJvDcUAxqBhngB3rLDaOc037NURGIjiDyKSP7vLIBQ+N98c8DvBXHCLiy7BHguIBOiEeHsJO9FY741i1Y+C1ym9nYXhQEOub+PGWsvC2wB/wgkZMHHgmo7ZL2WHdxwdtDxs1rAVF/s+YEyQqT2xSHbGIoBXTn0q4B/SVqsRJJvwDPA1SHtf+iEjEt8nFQMbiXRBteO/6qf0yFgujL0UEQbuEZd/6gEWuCIf5hkJl87pPSHZoBLMR6UtJTF/AC8APxW7YsXlQFN4DTwQ/WIy2CCnBa/G/i+2tdaxKS8m+Z3N/DVEvcDfgTc5o28LgwDdgMv8f8BubhkU99de44Db/TauxAmqClkviv1tBKuO3DzijrAXWpvcxE0oK7I4NvArawOfA+4XZFff54McEOyL5FknKzkq26cKTpNksFrzzqLrjaj9NfleOMVWfJU83rGd+m+Pi8NcNK/JdtoJR4HGtY5OwO8ZtbETG1G6b9TKrgqxPf7Bn35vvosWpBVA1reTITmijHA14JtaX9mLaiRfdz/W8DLK0h8Xwu2gG+KHvWiNKCRSrysIgP8dps347pblA9oAUdLnP2ahgnPeR3QwpxwN1CyuwymKPLokTsDaor57/Amz0YrTHxTh+wbWfPF0/qAyv6PnkQWZVlJk9UEVfb/XD9QaEesVdn/V5miVpEMaFY0Z64pyV7ovGhJoJk3A9zkq1vIa8UgSz1M3cubAS4E/YHHgMoP8L+luV/JkoqdJgx1i6qPARdWxA8TijYyzoCriH8uE45Wm/bNNxRtVwyodk2soGJAxYAKKgaUmAH1imRh6TMtAwbVMDTjhiMGeTHAZX/2UvDGpksEHZI1clMlqSYdiqhX0j9Vp6w+qTZMa4JOVExg3HDE8bx9QDUOFHg4ogpDlywMrTJhgekzrROOq0TMjmF6Iw8n7EKr36X2eYsriX8VDR6ddoF6bcqlOVeSbE2Jt9XwqptwR4ODJFt21qcRzGlnxp1HMiX9EMmOhAPgfSvMgL+J4CeAD3v0yXV6enph2kPqAa4a7Ac+yrmLVgpbIQPJXJjNFWTCAZIdeHd5RO/Oa6X8LpIFa6vCBEf8dQnf3PMBZ4TMXpKt4ctudoIRP2RPeHMFmOBs/q5QxA89FLEp5PbKHFGi/YJ84p9Z5JSkM0dXe0xYxv3jzOt8Pijir4cmfp6H+DgbeUAasazwIPCxkDa/yFOUfCa8h2Qjv84SEP0syUFDf82b+EUc5OZPVP0jyfbGi7qZk8PrD8DleZ+eVAQD3NKdDvAn4J1LsJOWw+8ZCctZdbBsGRnghiyeJNn0Ll6SaS0D4fkEyThXO8+T9YqQxs0lyyG44eSXKcnMuMYSJnCiAk73LuQIcQKp70DOMJrgBA3zslKzHEixvewasC37eakii1rGPSli4Gty5juVNV2/PsPCuYgks3V53vY/j6MMh5WOro/pTK/tCU5aGpjZhs4Su8k7qyyaoLgzvm7W+xsTnJzkTkjqmdkjen+tANoUwgC/tFPHHfZThNjS9XrvSMJZ6nPv35j6vqXq35/HMYVFHWNVQbU+oGJABRUDlhNeAYwZfccdMPUNAAAAAElFTkSuQmCC
fisch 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
igel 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
hoernchen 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
pinguin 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
katze iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAOyElEQVR42u2deawddRXHPzN37vL66MbSAtaCLBVEECKLCaSgKGtDMCjIWiPEQCRAEBTFuEQlKKYighosbjQgIiIImpaooCjBlEUBIcoSRNkLhfb1vbvNzz9+55ceJjP3zsyd+967fXeSydxlZn7zO+f3O7+zfM8ZzxjDcJu6zR+SYMiAIQOG2/RlgDdD6eJNBwYEgAH+CWwEXpHj++T/yhbIIB8YkX6vkf6+JMeTVb+L43SCFuQDIfBvYDf1exuoA0cDf1IMDLcA4pekfwB3A4eq/0KgCZwHXCtMaEyGCJonR6POnwXcLCPjGHm42oATf0SI/zfp19JIvxtAVfZJXQPmxshGAyyQfRXwYWBCOjGoxB8H7gcOkH55kbXAMWLSGBDKlNwTeF4RXj9UG5gDXAd8VDoxa8CIX1PEPzBCbLfV5bzPAyuBsoijvs8AD3iqg6wrCaPmAz8ATgE2AaMDQvyqzNz7hPgmQQMy8tuzwPrIYOy7CPK7nOMWrq2Bq4DTgTFgqwEgfh34s2h1JoVGN9IPrS/o8n+YUntoAdsAK+SeP5b1Y0z+my66fVX6VAf+CBwi39MYpKbIkZ+WAVnu0wK2Bb4pTFmp9ObGNCB+ICIH4HfAYTJ7S1P5YEHB93JM+BpwpMjXFSKSNmYUEZ2me1Pp7GnErCfX/FK+HyXPGkz1tAz6cL8QWAh8RHX0Klmcx1ISfiIlk7Rq7AlTmhHxaOT3X4nKzHQhPn16CF863ZCRf7kw5Wr53hBi1WOudb99Fdg78nxGCPcm8A1xkSS1H8ixLtfdJMSvC1OmBfHTMqCRY/FxC15btIcVwoTvdbnuZ8A64AL12Y3wsujsy4FdhQHbyIh3dsu9wHfVmlMWheBEmVV5LfYsIq9wBuzUg+7r1NSyzIAF8nk9cIXyOTmmrRfit4EzEzSoCnC+MHat3K8uv28S43G5iLvdgFPl97xGomP+nL54So0xSbsv+yXGmHXGmFD2PFs75reyMaYUaQ9jzNPSzh7GmKoxZkSOc4wxFWPMdcaYpjHmhITnPiPSTt3k35qy32aM2V+esdSBZpl3v4sNEIgMf7FHC9CtCxMyWp9OMOerMto8ESN1tTeUaPGAHeT8OTL6Z8t/z8h56+XYi/u4KTS4SmZbULQo8lNMP0eUogyhqsjuUxP8Ljsm+GQ0UUoizx1jWiJmdgVOkv9HC/DdO3Gzg9KoJj0kWS+wYTeL5oonNYx4HD3gh2rdiNvmA48C/5Dnb6uReTjwKWFKuUA69W0RnqqYsBGxVor85gNnC9OT3NtvFyt7jfJMOuZtVGouw6B855lQSRhV1S7rTVNEWFQkGNF8Kv0QFVsiKqKs4stxxlgn5rUU8xyzFgL7KZtgi2KAKXj0G9Fa7pPvfmRP0rd1pMqd6wy+k4EvKZugSHFpptoV0a8gy2sRl7f+PKaI7SlV1gEDwojP6BWZGUXLf6/gBT0TA9zi9i+xYoM+hAR3TkAm7A48qb5vEtk/Ks+ysxrpDWBxwXq66/tLwBtFR8K6wVKipn8DeFDJ2H6vHU0ZdYcDj4tGtEmcaksnSTyPS7sfwAZvCo0FZxVBQR89iK2EBboF/L6DTA5jREWpD+i4uf1Ua4MMRDKT/AwutmBigiveJGpw7emwCA/Bw8MODhkwU1NpWlPJgLLIwAexIcJwBs0a5229BYv8a/fDHvBTLkJzZqi4CkUVbfYLAR50CSd6WMTwYuWtzGvUNCfJugyVRWx6bMvNguvEAPx50fZA0GV2OAuznHMNcLj6aox/pq68okURvlNbfg5GeHLfreXYLlpzDDoQvwXcgw2AmJzGiHOW/QebS1AT/83CBCOrF129JG2tBT6ODcJvAvbAArJ6WQsmsCACD7ixyFkQdBEbB+b0rzsRcDdwiZj1j6n/H8Ni8WtYgGwRbos/AJ8BNmB9V9G2tsVCErMqEm7gvQ3YvofBmJkBVawTqpZTHFTk/mtjFnyjfu8Vr1PCZuxcjIWQR9sKpa1REUVBDyIuLFoE+X2IBbdkRN4DXChaRKA6EKpFfq6a4nmJYoAnhPijSm6HarSXsB7Uag9KhE8fXN5+h4DJqpzy36gEvwcVpDB6Thsbwz2xhxlghLg7KcKbhJH7Ihaw1cwxsCpy3cVYiGOzKC3O79CxU3OOGEeUXZTzrNPiebO0tTHnOnMLFrdT6gKDHweuF2abHAi/FvAeCg57dhJB63KKnwD4C3BZCqK4degGsmfVOJXzKeABZbV3Cq6MYlNN84gQh77e0MU142cZuH6X0VmP2cMu1/jAQ6JmpolQuTXjPDYH5E2KayrAncAd0uE0SSAbseBdr4dcYr8LPV0GTipAW6ebuUWrphBtVQX7bij4YDsmiJFlqntCmHqGmVYC7hI1Nm0o0kEaiUGA1yNwyEaKARcXv5gnqnc9ja3QSaX6oiKipzJgLkhAGmsCrBfNZnYKDafcQwqTpwL4QRfPpQvkvBBD/EqGtkox8t8ZrrOwGaMnyW+bgGuENmFaBhiVJBG3PQPsJTesCpeXYaHgLfn9IGwO1t1d1MxArj9fYUez2C+HyfE+bK5vUluekuGfVYPKCPGvFWLpwLtj6HGiULgB9nrEM+oUjcXA54T4Y8DX5VmulHPDrPD0amSvyDHu3CONMQ8IlNvBwZ8xxiyV/0eMMYFA0ssRaPo5CbDwRoc9CpNfa4x5b0xb7ujJfxfJ+aE6/qgLhPwmOXfMGNMyxtwibQXSh7Kcd4qct16O48aYF4wxpwvdvLj7JzUaRHZ9ccUYU5O9aoyZJ79fKA1PyG6MMc8ZYw7u0Lkz5bwNsjs8flrsft0Y84Z8f9gYs1+Hts5XhNQbQsQR1a+aMWauHO9Q7Y3L5yvluprkDHjGmL3l3HFhVBhpw497riBDFKikZH0zUsCjBmwXcWM0gEXiCDtHGTMaGbdSpmlUBV0j0ziKxXG4oaVYjJAzkuqio18PfEG1765fJKJgLAZktgALEJtQbTk5r/tpFCxyXcToLAOPAJcCx6p2jFjPy4DVcWIoiQEfZHMpAl8ubicwZFyOb0TWkIpcvz1wa0I7E0Ks1cpqdWmknbazxIKuA+/Egriasjbd2sG1EofwezmmKkBbIfPqKSA6zjAri99pfwW9XwD8Rq1DJg0D7op8Xy6Lr9vuV5rLLuIp3D3CGK0XNxIWxpr8d1RKHJIbhSvZnAh+rqiwzgZpdkgOids+JANBe2X3kRldV2qrl8IdvhZbS2k18G7Vh9eAg4G/pp0Br4lK5Tj208j/lyh//mXSCa1WRlW0Wgr1bkSNjnoXlbIs5zeUKPISVMRu2xo5Hqtmw2oJwkRp1e7ChAB4Ve71vAyGijzjvcRk2QQdXNG1mFRVx5DLY0RJOad/xJPR8mgC/tKLsY6dG3oihw8pyet7Z2Sm1RWz/QzeWaeSel2AyJlgKRUV6qsmRI1KPcQkHgHelWA5x8HDfWXo7dhjkKQaM0O9iOWf1Rn5JjYKqAfUCDaHrSdknOvoOiGAzvnaqgdCNLCRqz3Ft6/d4tsJ419VsV1kQf02Np+43mM1qxfU6DUqnzlPfMKXPhwoLvCmEplPRunj55iuYOtALJLFd5G4g+nBpeBUycdFq/GVe2A18F/g/fJ9luzXCPHHewy0gM070/35e4x7JatY3SbBg1sINHG2imiVCqoX53T3J2QE1pV621YuBufRXF5grbr50o9ZKZHgYQrGJqG+u4qgaoa0zXYnR1NOd68DQ1XV7ChFfmv1iFOK02DcngYJXi4qNhwkGEdpCEWfaneCzaSPbr9NEF0weVVzXamzS2XhvqjHmHbmEeQauw04XqmA4RYCwK0DDwP7pgg7ejkYaYrID3Aq201qUan0q64mk1Mj+kVFnNGUBDYpUpy6MqUXOVbpkwiYim1WwcWq9sGWdtboiU2iYRWaoNHXHFomv3yCKeg+G0RDDCO2zutpGNDIOIW3lArqWfrS7uAdPkAce9GE8Xlx9/c7pKUOt86AgHkRue48v2+KQafjCOuwIOFUecL7YRFtjYhv35vBRG+qglNzsAjpi8Q90lTAgp3Fcl8sColR8ePYeEDcDHgIW0SjohxSITM3R8wRuCLEX4UFETwvNJklxF8ixF+iBqzLSThIvRCj6wxwYb9Dlc99jZpipRlE/A3idlmBjWqNYFF4L/PWYrR7iVq+l2JYCPwPW9T83qRSB0mlCkqRRWapcLfajyyRabo5vNA1wJdF3ES3g7E5CTtiw5ANVQfJxY+rnazlTrUiAgW0bWDrNvxaON/sZwWRaSJ2fODTwHdi/j8C+ATWc7tvJCzZVlih40R6JNZe9VK+Sc/5QI7AJqrN38KZ4Ih5g4iZmgIet7BV15dEonOoUmst4ATg9kht1NwM0H6go7Ex4u1mwExIk52jkdrOBXEGFo7T1VHnZXyXpHvfyrHY6oY7FFCbc7rr/GGKsp7IwrxCFt5VilYUyQBU9uEy4Pvi3xh0JjQyllvTfX1WJMITYh+QJYsyjzbj6jDfId+vxqYIjecMYk8HAyvr4HlM+l/DZmfertbKdpYUVq+H19m69wEsw8aE3zHAM+AnMoC6lSVza96NESBXVUXTCi9ZloYJx2PRbbtiYY2tAbEVrhAd/jTyxbBRGfr0q2ZcWu3IF3H0SRkNlQFwPx+ChQtmLcnWKqqMTa8McFDAJVj08eEDuCCfBvyC/pZl6xsDnKq1EovR2TgA7xAjpjLitrz1bR0MyjtkjCqaWoRRFvYxiNLpVYZtBvwlPrOF+BM9MtPvocBqLwWZ/EFlgOv8c2x23YYxbyNNM4vcuyvbKYPfoWgwW2WsgBLNuHmSKXzbXxFakHPUnQ18K5KFYrrIVc2g57CRpCzbuVio/GiO9qJteoO4CEfdE2dhEzbGsQkOaRZklxSxUGZk2llTk0X/bOArIgLnZ2jPYNOngkGfAVGx4LZjsO7cuHpAbqSOYQPYcUGgLMi+EPgYNkm6U3uv8tZXtAdT/bLRIhkQ1UrCHETspc0wBxxzyiGVRTMgK36yHy+HGKgCtMEkmPuT7V5gWDt6uA0ZMGTAcEu1/R9vV9WPVAr3ZQAAAABJRU5ErkJggg==
hund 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
schwein iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAMaUlEQVR42u2da6xcVRWAv3POPO69tKU8pFpKqRZBTS2GGqoCAk18UmKqaNWAWIJWI4jG+AhokPiIiAoJGLGKRtGAj0hQGyJoKhQDVpAgFv1BrFStYLRCW27vPM5sf+y1vYuTM+c1Z+ZO78xKTmYyj7P3Xmvttdf7eMYYxjB34I9RMCbAmABjmDuo9IGgPtBOGK8jV5H7JoEBwpz39YBA3rcT8BPK/UsHr4RD2ANq8r4hr2cDn5NFBfKbi4FH5fsa0IzcJ4hhCCP/bWScSz3hu0YMUT1FtG8CLwGmgSlgN/B29duqrCccNgJo+CSwGjhJXjX8BvgncBewBThMcZYHzCTc93Tgg0BLEKGhLYT7D/D+FOJ4svvqwH753y0yh7fG/OdH8roZ+O+wiSAnEo4E3ivvPwosUhznKU4+Td6fChwEbo7cbzWwXiEUQXYLeIMQIQ3+IQj2lajzhauvU79rAscAVwLnqTk21X+riihPA7uAR4A7Coq70neAEyOHA0+pRTQEgZUYTp0WAk2r7T0h3L8ZOCdhvBkhqIkRgabLmBreJveYFAZ4DXCpzMVXO4TIWtwcAb4hzFbPIRb7sgPcVp4CXqYmU1GTjRtrkfxvEvhpFzkdh+Qg4b5xCIsSxwd+GPOfpqyh2xrdmAdk/lVgGfDkXJ8BjmtfC/wicmBmhU7Mgj36B72O1xDOvxc4I0LgoVFDh9kGKWs8b5gmFRbQ6Q9lMDHq85wSwBsxa9obth1gRE0cFegkWPkDJYCnVNHqCIkfX+yeOSdAR4iwH9gzQsg/ADxWphjqxRBzVupx4jdBWZ7zDWZE9b5eXCK1sg7jXpDlvIhPjsgOQKxmlPNxzgiwQLjieGB7ZJvOR6gLx18AXC2iaKKM9foFfUAHgJOBr2Oda4xA4MoHlgKXAZ8WBuxZ5OY9A5zT6lTg41gv5TNY1/IoQEPFHDZj/Uv7Zfd3BkEA5wO6FdiIddMezmhBW7lxjsbGIQp7R/0C2sBi0X7aGTyU81UcBYKD5aKSNouqpll3gPb6bQdeJROoM5rgPL9tbFzh10o6lL4DAqX5/A4bmfLLVMU4NH1CTgzdio13h0UY0s/B/QewwZdouHGUYRpYoozSoGwCBIL8pcA1ovF0Rsj/k8U+mAE2iFJi8hIh7Qxwp/sS4Il57m7oZRdMiSh6R143hZ8h7rsYeIVQuowcFqMyFtw1qAxh04dxK4LwCjYdx5S1A1z2wLnYAPqY89MNtIfVOZkpXuxncEC1SgxmJOXS9Cu86XJ4woRxwxIJUcohXJObvQe4Ud73yv3OgNkOrBJOOVne75Dvyt5hjqiBXG+W8dbK63nqu16gJoy6StZXy+qcrCQgywArsB7PmRIC2V8A/ojNMNsZ+c2lYlWuAT5RIMWFLjk/znG4ST67LfKbncxmv10NvKBL+mNWu2BK2UnZMiiMMXFX3RhTMcZcboxpGmNmTHHoyOuZ6v61yOU+P0PGC01v0JLrYWPMJnV/T8aryquvvrtXxj1YcMymrHWPMWahjBV0we//r0oCRdui91cL7gDNxXeKGJuKBDYcLJLvVyijphdx1BLXwHbg22LFt2WMZmSnO3/WcSpjuhcLOcB6SAufAU79PFYQUjTQYiJ5mfeLTJ7ucng1sdnTfy3B0HPpI0sUA8Wp0UY+bwAPYL27FFRPPRWqXa1cNV5eAgSCjBuAD8nkaj0iY0mKWtaQif8SWKeQ1elxFzydosUZtea3AD/rwbXsik+OEHX0+cJw1V7V0LJUQZMBYZ4c0iuxfnavQB5OS5BxFTZ6Vc9xj4k+rL2wHdDqYSJtufde4JXYrAk/Azc6dXAPNthRJPm1IwRoyRnmZ1RX69go3w0qBtyLzWPKcEV4PWYRNEX2NzIiM5Tf1cWvskuQ2c6xy6rAl7CFFBMZEekUhr8Af1JFGn2PtfsJ8qwMoygQmejn1Jw64tx6ooAY8rGlRY/IOsIcY0/IzmNQ7nY/QYTMlCAPQ2xtVSfjghzyW5FgUF5kTDJbWBHkYJYZVQtmSsCtV4QABniecG5RFVSrZC9URPUyhj1XyDVRkADLRQt5rhJrafOdljUvKynHaToTEbtYaPeLddeLBayt2ROVBdxtTPfdqhgrOi805PV7Yu2mWaSB/O4W+d/BEtb8ImV5dx3b72PljB8pUV0rB+JC2Rn6WijfvRob4I7uJCeW0i4iqYMbxZXu9PFaZNyaOie2inMu7CHZwFfzvQcbsE9MXvAT0k9MiR7Jo4HvYqsg98cgbj82rHcTcFTENd1ShdJpV0NpQ84eOEcMrJYQWY/bFNH4c+D1ivHKOICfIy6QRHFW6eUAyXm4nSge0TcyW3WO0tnXASeoTGTt0XwQW8lejdGIAvnsSGx1Pipu7WqO12NLTFtKxXSvNVUe2y6xbq6tVGAz10V6E8pfviqDE01Xo9wDfBFbYZ8GS4F3inMvlPUZuc/FGaznMvFRycLEg6ySdByZ1MijGhFdU9iA0F2ioUzHLMoo/9UlIvcDEUeuT0UlxaM7MV+6pWQZr5JDlf23EKUiyG+kBJCqYj0vVJ95kaJrxv2Csrkx3AH6A8XRaUXYbWwGx93qUGaU+gWVDd0cgjWF8E4MMTqj2rCpbNjbRS1Mc7A1B+1Wnk8iSBtfnxWRYhTX+8AV4vFcqw54tzOuwEakwkMhhdIvqj4NAELgfGymQkOMmoog+SrgI9geRBVmK3QaQoAVJev0vdhAfl4CJKmKg2aOGSHAMSKOnJf2MXndI589JbtkDbZqMxyS3b0v7TyK45AjhqTwwlWhfAabm/Qx9flholYukfmC9eA+oHbPMIifJTJPkyc3dFoI4A9Zj4ZGxHDyVKkUQ6jruyjgp8SSjw32VxKCGcPWJmCyi3Vd7ZKLNAxQS+jI1ZUAYcnOuDK0omiQO+gS/A4Yvu4qM3kJMGyLSFKXhz1dPrXh7Djffwg5a9zPfoAJaX6/m9KNOHhpIn1QqYmjCO0s/rY4ApwiFqYnllyTkjsFMhq95Q7DtkbeIjZAK0+R3tnYGOpKnh2or49FVCriXSDoAuD7kYLHTARwP96ALbeZxtYKbFJJTmPtKb0o5TIxxH4FPNSNCN12QC2mkmQrNnXDGWvBGN+Z4DZxR+yMS1BOqhOuqMrGpiD9t9hmTWaetygrI6TaErG9CJuYthH4V/QsyNOuxt18O9YP3xrxjink7Li4g9kAUm5LWBsU67HpfjVsAcQoHrStAkUZpgxXRICtu7oE+JaoWgdGCPmhSpMkEoP2sWk0p8m1DrhPFb2fJAdypuzopGtCXpcbY76msqh7re0ddnhGXncbY96nMrcbxpi2MeY+Y8yGCK6+E/mvyZodnSbT3FOGLhddt15CVeOwy/Ep4O/YSv4bVcqMy8C7O1KJfyHwctVJZTfw5TJbF+seaduAs5QJHswTg62jiv4eBz4vlu0qbAkUql/QncBXVNTrThFV+0QTeki8DKU+xqqiupHsEIrPR0t5L3ARcLus+Shs/HlZQiSuE6l5uwNbf9Dsx4Pc3EDbgDNVWvl8sWpPF13e+XRczdvj2BYH3Rp8OBX0x9huAUE048QvcaIGeDc2heTDJfcaGiQ4Dt2FzUVaiS21RSHfrXst8AclapoigvTjr67HPvoq9tljZT5Jz0X9zxUv4CqZmH8Iyn0jfpvbsclhqCYi+tEtIfBS7EPi1kXucxHwN+DPcnjH1juXKYIC4APY/J1jhyQzrVevJtjSqqtE3ERrlp0isgZb36b7alwXOSvb/XyYp7vJo8CLxThbME8s3rpw97Yu3XG7dUn0VSetcFDZ0buxdcHVPj18bZBPO3ItEw4y60Y2Xc6MitIIPZWYNTPo9PQFOdsDcAhkb09mcL0Xzqf1++ySnQvuH6Y5DPR5wjVsbexXgTeJWjahcvu9DI6uUB2ANewTV3+fsX2Mriv4iWhh+1S+aC1jIN2116wJ558mcwjlezOsBHB1tydgH+x8YQS5rZTH0UYTa89XMdW8cIr4Xc7i2cmyJkWRiM5hPTYSSAktbAbyRG0X9zweeJdwbcBsAXUSPCgWY138K9coVS/McagGMoe1wOvk/WKs4zANtmIDTpPYzJAtSv6Hwy6CiDFYHFwrtkGcye4+u4nZR+O6+xTtphunGt4sxI1rwexi3FdiGzZpPb/RzxypfhDAcWGlQEvfulLlGiUUIAYpUaykOTCIfKh+ESCOIF5G1+9cziEcdEbgoAgwhnF6+pgAYxgTYPjgf1owi7Nz6hK7AAAAAElFTkSuQmCC
fuchs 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
eule iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAB20lEQVR42u2dQW4EIQwEacT/v9y55LRaZZMMYGyqpdwiAV3YY5iFke2G4tSxAAAAQLUA+PuvmpaMqy/oZDUQfjOuVCnIyc0v8Qww5r/XCBiQMD62CjLmx5ehxvz9KehJSvqvOTp9MoxDZp4WGeMPMMIjcRwU/lpsyCsMsxURNxtddSvi9BLzuDGyGUcKAgACAAAQAACAigCovBYQEUAEIAAAAAEAAAgAAECn/ja0qkwEFNM4cHnvYu393JnJR5Q8cV/Fm/dxHLEn1Ktsak1oT7dUQfrD/2kzbFGGUoairABuOnDsmyJArfDbOVIQAABQOd8aAM9MccL2OCOWqU/90AHPPmXvX7TXbtwN9e2R11mExY6ZMrRABNx855mjAXDh3EMPOubHQuiYHwuBh3DChzCzf6I3RECyCGD2T/aICOB9AABIP4FpiAggBQEAAQAACAAAQAAAAAIAANrFl7K23T+pHwsbdlFTQ78hIyLk4+FBRZ4TbkV3UJX1ISzMpwq6vgwVsz8+AoT58SlImB//DBDm57ms44ZbXPiSXnTfBsbHfvOSr6kG95mFGO8DAFBtcZRq0bd6N3RmTtXh7ZVeCasVvehpBKYQbzBhd3up7opQYwVOFQQAAKBIfQGtMWOtGXASVQAAAABJRU5ErkJggg==
koala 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
panda iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAH6ElEQVR42u2dTYgcVRDHf9M9Mzub3ZgNiYkHjYhZSU4RD0pi/AAVgnpRIbkI0YsXgxCQEDV4EBURNaCRgBc9eDEXQTQoRqJCBD0l5KAQgxgRXNwko7P5mJ2P9vDqkZexv7sn+1UFQyaz0z1d/3r1ql5VvXqVIAhQmjvyFAIVgApAaeEIwAOWyXsfOAcEwKz8O/iyn58Dqs49/Ij7V+R7Ua+0FHePSsQ1voNHNSNvlp9lWTGtZhRAH7gI3AB8DIzLZ9WE+48Dn8v7t4AjwHJhAmGkArSBbszvfwDcJNfVB/5mP/sDeCaBjxHnN5HrWsCDwPPOM5PAW1++9xXwJPBXVg2opPCCKvKwdeBpYCOwDnhsALy0dAJ4HTgU8rcx+ZsVtievvnz2XMrfeNfRtr5zL4AXgQsh12yXv23KwIvL+6fAGeBn4EMZEBa7QgKwIHRlFD8in7dlJKWltryuA04BL8kDVoCaPPAmASGKekAngjH7WS1mikMEfEIGVMeZUl4DJoF/ha+svNnvfwE86mhIv8gUVHFusk4AuCzCGM+obZaprjB6KIYZIkCuA40Uo7IdIRwSBNyVAUIO3mYEz55gdSaGj9QaUHXm5FPA+hwjfymRxeZXGWSDGGbyguoiuUkHfEKMX14KIl7DpmH+rsVmvWA26djPzBrQkOnmOuCfAU9DKZpcjFaITbFYptYAX9TmNmCPqFaQw21dilR17NAewbAb5RhECaAmF20Wb2VEV86ZF7cjgt1mwbKWRQB2XrooVl0pH/UEQ6LsjJfCDfUVx9zkJy1SdUrRaKgKIMlnVhtQzAYERQRQUxtQ2AbUigigqxgWpm6eaKiNUNaBO4HD8r6vGpFq2vFkRfww8JO874RNR3HrAA8T4Tspi4pKUmhVCQSjimB2UjD08qwDurKsrgH7gb/lxmqU40d/RbDaL9jFRkOTwtE1UR0w6ba1mKBSQ7EOJYvNFCZtO4hhLjfUJsp/xwSYvGsUNl5oZKfttmBVTZOSTOsFdYEtwGdijNuKN2HJmLpgtGUAu9wC8J3cwEHgblEnzQkQmozpCEYHnWnaL5KUd+evFiYPfAkYVbxDyWIzgym7KWQD7Fy/AlOycTYurq10VR7lrGC2wrENuVOS68SoIJJUAcSTi9HNmOqIzClJN4FQH1ghK5GYQxlM0gdZp6C6s5Q+4lQOaBiCVAE4i9cRwTCymMFLmP9XixpVVAMya0BFsFsdZwfiYkG++LaziilFSlTajlZksgE9cafU5y+2NpiJi5/FCWAUWKMYFqY1ceumMDfURu/eAHbJ/7UWNH94ogscAPaGRUbjNGAVpl5fqRiNCZaZp6CWpiQpKyXZyiMAX2tBKatW1M8qAPX3mdu6IE24zIPCrEsqjOHXB3kRC7AXgMfR5AslpCkBmlE5AS/ioicw22u6Wj9a2AB3gXsx23r7aaegP50SC6ViAugA92B2Z/azhKM19Exp0dE+plRFy9Pn0NnxVQC6QUNJBaACUFIBqACUVADzWAA1FczQsK6lEUCHK+XnGgmltIBcOywgFyaACa50RlRNKG+WWSbYklQVcR6TSK7laMinFL3LqINpFrgySQA67XDNincjbYBuR2Uo21c7aaYg1YA51gAlXYgtbQG01QYMzQa0s9iAHpqWpMQWBn5aG/AOppbRxzSc6xDR6UMp1ve3uF0ULFuCbapdkq8Cz4as3HRhlq2jOk5d0PvAPlI0727IF/uYdvGXMfsDJpzeByqEZPCbMuc3gPeAl8O2q4ZpgAV5BLPb25ao/4LplqI75UncKT8FbHAGeUuE8b/mHV5C149pkWQT2Ibpuz8aV+++hKkl2JwQrCxu03FdZrwYl8l32pbVgOPAbuCoaMYlxfyqkb9csNktWLnY+VGufSXDQW7jmB1/W4A3MV1B+kt8QefyfwzTrPsHB6tSzpAJE8KtwNfALUvYO3J5/g14CDidBfw8AsBpvzIhPzyxRJt4WJ6bMhCbSa1pyooFdR036w6Rei2L1BcBzQjPpwWDZt4+q16B3mieaMDOrPPeIgB/XHjeKRh4eXvpeQWMT1/crmOycDsqD9bhyilzi2m+t81Xx4XXfcL7aJrjqsq0AYO0XHzgTcBHwO2LXAOOA0+Jv7+86JqoUtJ5wqPiC6+VFXMHUwUwtsA9JPvsFzBBtZqscKccnpkPCRkb35jC7C27EdNvmgXe4tI++2HhadLZ6XKZeZQRc09YmgbeBrYugmOvbOewrcLT9MBJSYWprCnInpu4ChP12zXQf5oF3uvB8nAAeAXTFdEro5dGWQKwYdYNmNNEe/JwI4uo7Yzt+bBR7FyjjGmoWnL9Y8fJH/hDqK8sVAJCsZ3unvDWKbN8pzqEmpfGsGtpmLt6nkbZz+KVDJDvJKF7wz7+4xrew+XHL3NQVEvsDuhjdtjvAD5xEtF152i/NCvsWed487DDn4OUJ4CHHdJsTzb1Mrigs04f6B3Co19aN8kgCMp6+c77vUEQNIPidDwIgu0Fnmm73KMoNYWnMF4LvcryggZ3gbQxmaFtYrjGMA0rokre7Znv54EfRd1rmMTPNzICZ3P48C3gAUyipCMj9y5MiXg/RBPcUvLvZQXcAL7EHEkyUnbxctkCIOIUaR9zrsrKiNyBPfrjO+D+EA+kV8B7Gbz2W+C+iKNY7LOdB64fuLY6jB56wxKAkhbnqgCUVADzn/4DsVmP2CwgbhsAAAAASUVORK5CYII=
otter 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
papagei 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
krake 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
flamingo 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
faultier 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
wal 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
loewe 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
tiger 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
einhorn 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
delfin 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
pfau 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
falter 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
rex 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
drache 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
adler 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
schwan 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
geist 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
kosmo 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
lumi iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAACIUlEQVR42u2d247DIAxEMyj//8uzr6tKe2kDxsbHz1VDZjw2GExk+8L22QACCIAADAIgANtj94L//D6t0ub3c5JxhBHgJAC4ChFj4UtnNHfNAe4MMkkYArAIApQgNPjhGMsrYCcJ5cBftQ5QgsSYdt6fIQf4aj7zmaUAv+GBevm9J3qpHypQ1Qjw9VkJQAGeqkljPSYE+RcQvDD0uEpYGkGxNsLLNGmMxyZhT35pn5CMR7CHeJEKtDiklVoHfFoqfgK2KUVQ7aQYBwEYBJxMgBrgIRSAAjAIgICWeaBMNVSATwhqnQNObKnx6fsBkJCkHA0J5ICaOaBTK6VRAApo6/3h74wCkiugcxu9UcDVu0vSi2otDqjneKIKVPVYiq41J9j+8xxVCaODKuaZBHTYP15KgA/yXmWeDY3CIUTsCdcBRiThueCIUxHY0w6hHwngFr9ATFbdF6RkLU9O1AOhiBDkwI6b0uX0e7EX6IPeXr9Z63nnOdETiz+VeieMnaJTHgubYjMNZR0AAdXm2XRJYj0IcIdV+Si23HcHAtjNCsTkLlD0MiEIg4BuBJAHgrBAAYQgCOBw1UYMUEDyECS8HwW0T8LC+/crQIDPlWVcWcZ9QSRhVsJ4/7V1P8AATw44qmljxp1xKkZMqvGOh96jYurQ6WdDMzZI69TDubrWftOlRa/yHQyEAX3vsZSZnzkU35TnWgNWwhCAQQAEYBBQ1b4AC3tt2vRh7qEAAAAASUVORK5CYII=
flocke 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
gluecki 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
amor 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
eiko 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
krabbi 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
kuerbi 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
ICP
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
pinguin iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEUAAAAzQFr+/v4oM0tdaHwAAAD9mTsqITNwTGlOWG0oNEpKSmIqNUtJSlcnMkomNEooM0oqNUsqNEw9SWL5ljokKEYtLEFLPVNudoenq7PJejCvsrzEx88cN1FlZ3eGipizbCrV19x8hZWUaUe3vMS+wsrZ3ODp6u0kLkh3SBuvdUPbgzPbhjjWh0Hf4eXpjDb/mTsAAEA4Q1hVUFaVkZr/xY8cHDkfJDUZLEYiFgYjLD5oRF9lXmumYyaibkK7cCvDdS3Gf0DNgDvAvcPghjTujzf/mjv/mTvukDf/uXj/7t0AMzMAQEAnL0olLkJjbYCBXkWepLD/mTP/qir6ql/7qmD/v4QAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAoTYaAAAAAYHRSTlMA/v/+/iP+///9Lf6O/XUYTrHO/80P/////////wv/////////////MTv/iP///6dwBNv///8JWg4oc///UP//aP/H/5L/UJO1//8FBFaL////BQb///8AAAAAAAAAAAAWx7ZJAAAE1ElEQVR42u2a6XajOBCFI0QSC5BtwIl3u504ezrpbN3T+77OdM8+7/8oow0QWDbGSPGZOdxfOQi4n6tKhRDZ2KhUqVKlSpUqVapUqVKlSpUqVar039aO4+ysybrp+dcAANfFAFz7XvN+3R2PeANIBUDoIttG2HPuy71RB9xZEmO4rjfuw78+485FEUDdfNX5anui0CYIvuGadObaR0GAzvr8SSmQIADHqD9YrNAoQd7vNx2DxhL+rA5s0FifPwAEwIYmCILl/BkBCgz0/mX9WRKQ9mfDcGl/ngQw1AzgFQCgMwF52isQgGIh0FuHfiEA/lRYXwAMNIN6MX8+EXQ+mgsGgFeBxl7ggKIALASOxjlY0J/NRFvbTPylcAbETNTWhUFxAK392EvdGu7uqiMC6YgMoC0HAZTtt6kUBJAPQKkIdM0DOQPUBndvZ2PA/Dv9EUyaoa4ikCchsxlPrLESAPctKwoOBXAdTTWYjfN2e7SbBeAD2y9kAE1V6M0CEM0BiMtDYxUGKv9sGc6MMABfdw1Sm1usCgHNy60MoK8KGxmA9y+YTaYIyOwcvZ8FGGoGSEIdHbu5mTMQalsWOSoAegjvP9xieriP0yPxNMA65qGDxU6Iy7ZjIDGiHRcLd8GAeZOk52FyIq1CpKkRNPlWjFtjcuNYnPZ65x+p+cfzXu80eRCL89hFuKlnQU70vFbLEvR6rx8wve71sv612nN2madpRwa2a7GiJKPu31EC/uqiqESS89rswtILw2PIldxY2B9YlnXH/f8hfx4IBAmU67jklpC4TRICHuiuxfTt7uvXu2/8766bImiLC4Ofyr6QxAhuXAHowlLoAsVV4LaT6/ySr8SSokLrWHPUSRZHkkrMhCuoAhhZc/WrCgCuDvBdBYDm+1tHSAXQ1FEBMUB4tADAmoQKAL/MrtgMQNdaqK4CYOUdI08BgKwcIQWAV7IHyADTPICpAgD+rCUDDMDKlQrAKfEUSPt38gE6CoK6jjnAAPr5AH0FgL/irsQswGE+wKEqB9pK4Cgf4EhXEahKYIka5FWYRajfVxeIOgGytQPwPrwMQMiWxOUB6qon0ZIpcOnHIyMASxThhXgx1AsQLToP8gGm4q0IaQWwBcE4H2CPvxSlQ9As1wcCD9kuWHIaIP5mbrtekNzhuFwndBrkR/EQXOQ3wlAEoOGUXJXVpfiREPAk7OVnwBYBkNa0qz2MHvMQBrSNDoEtCA7zAsATgOBO8loTPF5xZyBIXiwcJAhyHsgdJBLgSLdY+YP2VTP5Bw0vIli4KOxyexvEq7Ch07zS9NnMFgQLesFA+PME6P5yzPceCcFk7qJ8FPkb+XrsYHb3cO666MCsfxQDYhAqG+LvtmF/umEmatzuDGbS3xFDLjT2ryyfWls4IrD3UgiDveg4xFutT0bs//hMd0NOEwR73J8OJpPBtD+OD+H2KT3r858GAB6JDaFXEkJGGL4SJz0yANCKNwXf7t8oGBD+7W18SssoANH5PsYopkCIbJuey+MtgymI9e7JM88n+vHsybvsmIkUPL1Me7RONmOdtNJjl0/1egubN7LN2WZKZzLaG3FQqzv/pWeXBKL15cPLzRm9/PCFjl2enchHNQMU18aaCTQXwZrcV8DYMK+1mFaq9P/UvxxVY4z+8fVSAAAAAElFTkSuQmCC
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
faultier iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEUAAACzmYDr28iTfWkAAADEsJwrIjO5pJDCrJeahXCslHzxubeijHfZx7N8alnLjIaag23NuahSR02Re2abgmubhG6ag21HOkSbhW+bhG5nV06OeWRxZmnnybs9NEOchW/6d4fj0b2PembipqKAbVqSh4eii3a/gIDDkIM7MT5GLT5EOzGVemmUfWmtV2i0q6pENz6TfGf7+/xgU0OEcF2Gcl+VfGieko2kgG2hiHWgiXPNy8/f0L/U0tbmb3/uzMAZEwxdUFVcVmNgN0lvXk9xYFJ+all4cX18d4KZZmaAgICZmWaqgFWinqb/AADo5+kAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAADABf4WAAAAYHRSTlMA/v/+I////v/7/f/6////LP//zheNbf+uSv+v////yv//kf+N/9QE////Oxlw////Lf9QhqJH/w6WuP//////Kf///2dqhP//BQQFBv8B/wAAAAAAAAAAAAAAAAAAAAAd3lFTAAAFI0lEQVR42u1ZaXPjKBQMUiRAAdmSI9+ON57cmSQzmWvn3t2Zva///2+WSzIodmILNKnaoj+4ykKim36PBxI7Ox4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eTbHfHfWLYjgsiv6ou/+NuUfFCUmABIT8l5wUo2/E3u3PCSFJyV+qYDrIsN9tf/BDTIhJbmpoNxjfFxivZFcaIiahaE/CaZ/R38NfSuiftjT8+UP0HAhBMG/FhP173ddNQPCkBQVdTDbilwqS7uPxSwXAsYIRJmBzwCiCycjx+AHYVoFDD07n2/GzucAUnPzpTECBE7C1AgTeukuArfkBiJiCkasC0IBfpoGbcjAkoAl4GgzdzICkkQBmAXIyE9YYgCJKZ4cBw+GMUhbwFVngxIJVGYAywWziMEMrLLDPgqJuAKLBWlBUt6CwNqC2BMAsuBdZLQ2JrQV904AoeBCREQPQtxTwzjCAux/m59OVNmTT8zzkcdAE2KehEYFZENwM4jgexHclZFPWEOeDmyCY6UmQWBYBXQAff85Y/r69/SnFxkSgOGUNB//evs81DxCPQddZCnB+zId5ML25ydNQFxCmuTDg+H2Olwp4DCyT4N1SAGQdg3GscJ6mcMkP0/RZ2TLm16GrWqRFgBlA00FJE6cpWQrAaVo1DFJaWcAFEFdVgPNwAw5KHkOAzE1pAW+oBNgVw+6SH4kZyPr/+JuyAOkhYBd+/SgbxFxEpYDIKgtHiVGCME+1qbBgMMZGEo4HLDclf4qrcoS4AJttSd+sgVmaqix8lobGkkDDMgvHaZq1IkDkPFAKBqkcf8ayD2daGnB+EFTTgAuANvOw0MrgHsOMM47zEKrhC9OnygQY5mOuZ8bv1IqxzYI4LNmTsw7aE6BU856ynPhR/0+pvAt1zhIXq8G8Gn+n05Fd75VkxzkFMuyA5sflVXUTu70KgRMBZ6zHJ6aAQXweL6uPKeAJu/2sFDC3C0GSiGLUKRXMquXvQOOvFsdZyc8dSABEdg4UIAkZuATlwWct4FzBxQUvjh+WVz9X/Alhj2JglYR9EAqQlRuiN/GX7xgG8ZuVuzIin7VaDgvZBxvHsh5ryK+5gOvcvFpuTLF62MaBnuojVCW5thvPLq4/fbq+qO2ODtXMLZ/tNed/HZoC0J19IDw+hncuIlNA+LqxgElNAA02Aq0JmDQWENYEBBuiJiBsyv+8JgBuJQAsn37adDtS9YDXpMAaIH0aMjTdkjytRWBjB+RaDK0d+COslYGtQgCjyoJ/mibBQvEnTQSw/agqRYvmm2LJD/VXk02noVgIsVUE+DyYhD3MP8GDbZIAKn6uoBdOntu+oLPO4DYWULUV4jGwfTkXOGG9bWMBLPkjMN9x8pmMiM/fm5YCVPFD7OhzcVd8ddzwE0lUxt8dv1KgTIge4lfDd8nPXtFEt1LCvQoQRBW/0wODUSJ6lhLWfijLKnoEsOOD1C6R3goJcOV0pFEFmGDnh0anb4EaH+JHpNFsPT0bftHG0SE3AS1ZUEbFa9oH9ptFGj0kuJUj5N8XITs5gpqGFWDuELYALP5qQcBVuTLCNSJEaLBcf65aEFBu0cUBKhehqUCCHBCM7bfiD78jcA3yCB9KiP0XxhV7SwKuQhO493IxmfR6k8niZQ/XGtsIwQ+vTI7e5W6Fy57Z9mrXLbei+VmnOdo1cKRL+6ouOmWXIz2aMBG9ydGL3Tt4odp+udSvOhawPXYeWYHjJHgk9gYydtrHo5B6ePw/8R8PiGLsEq265QAAAABJRU5ErkJggg==
wal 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
loewe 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
tiger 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
einhorn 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
delfin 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
pfau iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEVjnp8jZZssnaYbY6ZhWmhkpdyjqJLj4uQApZO3kyTarispY5a20csrUXxhZWx+goyJj5mFiZOGvOlkeZHZznITExY+QkY7YMRDO0tDRUmMjKGqyqPA0LdAY8GfwGoAAAAYopkufsGe0v4jaKP91Epamc0AAAAdTtcvd7CJjpgqITMtp5FRubLnylU2hMRMh7YZmptytnkXopnQylkXopkWo5r8yjNGjMezxGQSppmJu3IXopkWopkWoplKrYdOeK3Ot2gqVs4phK2OxfQkaaUrRmwjaKNWsIN5tumTlI1xhZxIZ7xneqgiaKOGi5QyNU0Lnp4sY5kjaaRXkL7QpiiypnkiZ6Kn0u4rqqIeiKAHp6cpKkJ3fISjnoIXaK0AgL9iwSMpAAAAYHRSTlP/nv8P/////wT//+D//1yncKT/5P8oOv//PAX/////AP7///7//iP//v7///////7//5H/0jD///8V/7RPb////////y7/Tv///////8/M/w//jf///2r///8I/4v/CwQgFQW3AAAJTUlEQVR42u2bd3vaSBCHZdyS2Eku5XqJQFIQCAGimN6MKcbdPtuJY8ff/1vcdu1KKxAC7p57HuYPB9Tm3Znfzo4konz6j01ZA6wB1gBrgDXAGmANsAZYA/y/AcqFRqNQ/s8AXhRUZIUX/x5AjRvuQ0Ml1njgglJbHUCtVVLVEgs58w8IWErgEa3aagDK1F0LhbylctZCKWGbyqsAqLnuSmCIl6pgYEutJHxdOgAXcUhABGhZRIiCf5aTJQKUhQGXcAAcW9dtB4+5JBxQXjpAQQw5jIdV1ZFVLbKBs8LSAfAA60W96FAnDnDe7YI/7hawu45DtByAcrPVal4yCVpFd8TAbN0+SSZPwD9WLPOFRaSIdqOzHuD55cgANVrpakQCdRxyvYj1p+vHSWDHup7JZCyKp+t1IoIyd34UAE5WhVoTe+yeJDtdGnNd70CAU70KAFBGup3kCcCAIWjWCsK0jQAgyApebYQ99oD0iQYIQAYBgAnRA187ut4mJ4SZlcEATdVrIAPQQzKFxwhEMEFfYQBiMD4p+LVHchByViph5x0GOIEuTiiAA4fcsxUA8EVV3L1+gEIEAKwAq26zidcmY2QAlm4/PdkfMwhgRABSOAV4Utp1a8asDAZQuYlHLmnjLB8TDagqmne/YwmQSQEUYlNcd1KqUQGgB9umBFDnymmXzkPiJIMBAJ7ePVW65Ng2PbO6CAAYlT5J9sCQbXfELCDwAMexMkiDbMhEAcB3qpec6CRdEQDgLFSgfxz0tuqWIofX1xcsAVKaqX+HVClAoEydh8EALXwZJCyQ2CoZcr1IKzGxGMkAWp2KRHQgVnaSCNahDUtIgHILtrpNVPtAVE/RdW5Z2n2WcQE4K+o7SVylUOzA5QqlRqFVnglQZvW3hDVQRLWny4QvBYj5tur6bZKrmu5Vy1MBLgv+2tPtoXEERcBiEvBEAMau1/UIxl+TlOnlF9YB+/hJl1U3ToOqrGrqT8e2DLw5BaCkygi4esJZPp+Hf5EG0UfpeVU/WykYgHa6IzDfqw5xCfs+r//8V9M0czngNgYXAiWXM82veT+BPaJzB16RfFEfAgHKqsr3HTR77VHb69w048AOCUA2WzGMGy+Ee5ojlChxaZQAwPLXPe7qfv1A98w7sGxezQMABX2GEDnzMO8/x2EXtGYAXNJ6+wQbC5uewNmh6x1aDM3CGOWRI4BlEvaOoJbof6msXZwiwirpO362vRL6KroHOUCWZd+zBkTwVIUqXkNhp1KdIULchNAqClcAyxP9+CzDCIIayaqQTBKA1rRCRFJ2KgEI5R8YykNeAqAQUV1OK8UNIsJTUkYt3n88nHkI2qRZPSUinFoJ8f0HVO0tai3sCP4RgZFzCWzUxtzSWVWbAgBuhBp8IdBHUfxjIbgxGOl8GWi0mjU5QJO7D1BssfzO5x/HwCXAZdnmqlmj6QNoisuANXLqnADn9B+PA4Abbi5YTttTUkrNFwJAQZ1mh9qc/vFsPJx60QIP0OKazJF/3dPmDQAh8K+RI8exhOdKGOCB7q/ya0ZUAchkQNZE4e5efcEAyqxkYLOFIETyj2UgJIG27ay6lBlAi7VRdqqTcpctEoBI/lEIOmJF1Lvg8m6X1PIAgCPsn0kJrvILYDQAqALjkF+T8J3ln6zANj0pGJFOFvXA1mIKkKgAjD9JWnxyl+OmAC/DFu4DPABRA+CdihYb3i29um8aFnHj4D4CWSgASIZcCMiaBB9qFb3TkDyGhTI97qGHQKyZjkX3jxelGHenAJ4wwRtdnAHy4Ejhu8GRd6JIMmAOLtIDaWXUBumLgRkoQzbJyRJX9qwFfCUqtgOLwNW3dDr9S3rgC4w5ADvSW9+uPADuitAWnjI2vathkxbLet2ZUgQugJed3d0tPwDYcbG7u3vhEQFfj516nRb6pn85LstWjK+m3036YmtnZ+AFwAFICWiiCORPzbiGpNbwH+jLQJrYRVwSGmRXwbVI9uBS6IiapVkAA+omLQsNskGgCFgrMKUn9CBACfAMGhy7zw8l+wXv0USATt7j/mH6ExL03skF0KAxhNfg+rsfkJtvIgCYHFu7GOA1iwo6VwDwv2RUpG/HCuApDXyisqFpAoH5+lt6C4XAWwpgEdhCYK9N3j+wa/DMpwSe+hSkb9Omvi+41qh5VYgTcJhTdnaU3CEvD1eD7OTrqO8LhuwSXE+GCEAdyio79gExe0fJkkrk+jfds4fRAI40GUDcvNoz48b4/uDVAbNXB/djI27uXfHHcacfRQH4fsZdQch4drufSCT2X758+epvYK/Ah32woW9kBVVwdrYZAeBaCwAwoHtgfxwg/4Dg4A+8pW8EAEyRQSDAsyYHyI4T1H6nGdhnm8ZZOYD2PDfAUA7A+U8k7j9C9x/vuU0ugXj+cG6AMylAtp8Q7H5//17c0s9KAc7mBTjSpADjxEwbSwECJ0IQwJ0UwEiEMEMKcDcnwIZ4uilNgNxIEkzxChtzApzJAEIFgIbADCeCAIBNTQYwDgcwlgFom3MBDKUS6IcD6EtFMJwL4E4qgURIk4rgbpEIxOeRABVBZZEIDCUBiFfCAlRwP2YuG2C+FICefAGAI03WDMwjQvSsMEQpDDENzUo8fCGm0xA1xALBZuRCZBiUoBI+A8i/UYlciLh5eJ0zWKszDhsA7N8wryOvBc9nLHV7BiMIsxjApaCC/efOPh2dzWjKAvuBTbQcXX8HgjQNlgUjVBGo0AQA4X1HQdjYjNIV3w2/4w85gwVhe5b/baI/4h92t8O7zQV/ScUTGLPGX/H4X8pPuYaIACNMJTCoe+B/uMzfkg07N/iyWXhbEBh+g1kupP/QP2Y7MnOGiyCdju9d96ACHX1a8q/pnjdyNyy8WXxz5DbH9/0x5z5nXj+v4DelLAjEtsfv3/ehvR9vCzvCD38ugN/epSYdNwpBBl5hT1LvflsBwA8pYJNOJzfFO3iD3pnA435YAcB5ClvH7ORkgciBHxFoHXLQ+QoBQBhAHCAF4biBn8B73c5kwg45X1UKUhzFhw1ge3vw7wfOd2pVKfjxrejj/NfPzH49F/e9/XG5AMTNG97N42fBHnm0N2TjcgB4Nz89vgUQ5+8e33z22ZvHd3Df28ef+K1LBpjflpGClfoPKcJVeZ/zPzgs2fVi/8dkIafr/2e0BlgD8PYP8eiPo7fQF8AAAAAASUVORK5CYII=
falter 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
rex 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
drache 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
adler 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
schwan iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEUAAAD5+v3m6fIAAAD/01vZ3OcqITPc3N3/0dz7hzzb29v/01v42eP/6a3m6O76+/3c3Nzb29vV193n6vNPR1aqp67b29vzx9bm6vREPEy1YivIytLKyMzX2+Xl6vPl6fOMh5DY2Nj/1lP/1FptZ3OWkpvJbC/b29v6tYn/1Fvm6vTl6fNmaG95c3+9wcrY3ej9p3D/1Fv/1Fz/01v55dk6MkNjXGr/lVD9n2EUFBR8doGMj5mZmZmdmaGlqbKxsbG+vr65try5vMbeeDTfhEjAvcPY3ejZ3Oj/xJ331nv524kfJSUgICDe4OTf4eXf4OHU////sn//32D//wAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVu8JIAAAAYHRSTlMA/v4j/v7/9///Lbj//xMHFpDLK///Uf9Q//+q/8+Nsf+0DzH///94/1Nq1zv/j3D/apHM//////8m/1Ba/2hzi/+F////UJP/9v8pKH2A/wb/CAEAAAAAAAAAAAAAAABUHATOAAAD+ElEQVR42u2aZ3vaMBSF0Y1BKXFtZhJqCBBmIHvvvbvb//9f6r2gqS1d4aetz5cklpLzWjoakchkUqVKlSpVqlSpUqVK9ZdrbS1Z/44kdRIF2JOkvQRsV523XpN02Z3wc+3HzAAWpF0LRDK1av6wKy3MEEDaMb7uWADO9zMFMLJnN4DZBHoaZwygu+46ALsWy4wB9jqSq85eAgCTSgFSgP8GQBm8TAd4GRRm4T+g9HU6wCvQgfjXb1Mg5P1UEUJoWxHrn6eUvCmgebH+QEiCBBH8hRJE8jcIymL8C9H8dQIoJOpvtIEIglJkf52ghO+/SEkMwSL6BEQhDgCh2BNSMVYD6E1QxE4giSnkJmhDXABo4yaAxBbqUBxAfADAXJopAwApYS4CDP4EcVEqsjQA4khUmRpAbwI1kVlYwHwc7IF6q1udbljttupC+iCwDrZyuipTQgEVo6QnYBwEIlA17Ku9w0kAw//0JtA6VMAgPNBtWpS0JnrBJLshpIY/EBd97V3Pmap1N8IAXavkMFdHT6E/g9WcrUoYoOaUVNFT6M+ga5OrB/3rbkENfUX0ReDCyHkl7GOT1XoWwQVyCv17EeM9Hw5Nm1AITnO57sNE26DsSoKboVYoAvv7/mFoDBH0PUFoKfSSBs/bR+90HW0/g5dP/AXRBQAw09irHGzoj8A0d3SsF9GNg0rPVxELwF6K5HlT3ogY9vt3lvtdv//dS75VT8abCKx5aN6RR3Df/2Crfx/214UG8EVvUZCXAn/Y8jp2O8Drdbfakmz83md+/2WwABwC2TfPDC3/oW+mkh1/CwCWcfw9AjmQ8v3h9vZwP/BIDvhzE5TBlWwoygmJVdEV12mFAj7F2o15GnPMhmoTAQCa/AHgA+CIQRMHoImQQC4AYE3BChbACmMEAQsAVIwe4AFgmwtG7P5hgBHCGIj5DzIgjIMxHsB41hlESWGZxz9MUE4aQOFdCVlOyXi7QMUEUHgBmE5oeKfCMR7AmHstYgHI8q5G3jAYsRwUQnHEuy9ccXc0BbbD6hHfcpxRTYKmwnRWap6OKOZ6ssJ+YKksl1V7UmA8rVfLyzg3F3lI7KSa6cAa+8oo7rWZkJvLfJybUyH31/mo85Gw+/PIt+fC7u8L0T4/IOyjLI+N7J8JKM02HoXYq09ZQ28jADUrPX0TALCVtUV/F0bIUqfOlgCARtbT10kGAOqr0BAMYDeEsVGw1jtKg4UNkV3gqHR+da2129r11XkpXCaiCz5qIf/1OVfrIQLtE663bXPpt9k8mfPpZNOPdmk/RXW33vRW0yEa2ubZ3ITONjU9JiXtdt3/FBkgvjIJEyCHICF3BoyMeCVimirVv6lf/0VYNeIp8hYAAAAASUVORK5CYII=
geist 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
kosmo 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
lumi iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEWroU9mXVzZuFDu4F7rzp/xz2Pn5dLbuV3v8t94bTqekGuBcT3z35j987j+wD2amoDYuGKimpL/gIDrwU7/wD3iwl7r9PVLOkaAgAD6d4f+87rz8848Nhw8NENEOyCGdkCcZWZFMT2slUz/AAD/vj07Mjz/wD794Dj9vT16dULmb3//vzzEt5N8d4L/vTr/v0AAAAD+1nL+5Hf+6I7623P+4nn/54H4y23+9cv//YT+8bb+4nz+7ab+24Dq9fz73Xf914YqITP+vjzz9/B1aDj/5YCVhUf1ymiJekLcvFX//6v4xlz9xZT///9lWTCCdD3/uHv//wBPRybuxVP/qlX/v4Dswk/buU/OymbewmfyylX//1VbUizc3Gjs8+7/vIHLnphKAAAAYHRSTlMW/6MO+UvpEGU1/zccV6MC+P8Cq9rmqv8C/6QtKf8tLP//WAHI/2sdahn/r///PmwA/hX/EicQ/v4F/v/+Ctwn/v/97TolSAdD+AP9/gE1QP8BMHEDBIvKCfxOAzMHlv+7uHC8AAAOhElEQVR42u1bCVfbuBZ2VvYCbaF9XYbuneUtE0W2I6iwSUhNAmmbJmEtzP//F+8ukmPH2brNO+8cxKGhxNH36erqbro4f/6Ph3NL4JbALYFbArcEbgncErglcEvglsAtgVsC/7cEXnYeKjvuqm7n7yTQVerqajBQKoKB/wCH9XZfrXf+BgKw7r4aqEgVpFRSLegFDa96QRXgd05bqZ9LoKuuAEdLqbUQyouH8ITWwKMQqbbq/DQCqv/mza9vlQQ8xJSeFPDlSenhz8AsUvLtr2/+3b7b+QkEOqr99o86jDsS8AWCEj6IQgIFreHbk3fwiT/eXqnuDybwsnMVFf5Tp3GJ64XVowyEEigLBSyAgbzkJ37V53NLYT4Cqh1pqe/w9G80rF+gDHAPJO+AEMjEPHFHax1dqR9GoNNXBdB175WZXkgjg/hVmv9ZAkqoaz1od38MAbWulAY5y1MzPaMJwaumVzgESOO+kZHUcCxUNJhDFWYS6MLZBrUD3ZcFnr5+SvuPHOgcCLsDwgigXsDfeGArVL/zvQRg9xVotwcqoMTlnfv3cR96ML8kyQMwvgri0YO3Xt1/decSOYEMPK3ALHwfAYUWDvAjLfjMC4GaXpBB4Lpu0HThi38K6I1Ltg9wLkg54dVR30EAjD6aPFg+fpvdlrDQV64ZhA748JP7CkUjhXmKzokU13qGdZ5GoOMAfkTrWV3c3t/f3158LGTTvQdIBp2/6CfgdccNhHxsHl0VZCuuYRu+kUCnH2ntgXYLb3HfjptVwKrX7weBmxzNAH5Zh1+u3sSPLqK9hAlUdNX9FgIdZxX0jjT88X5iLAYunMdTxqUvkgGI5TRoLiaffAyyQwutztvfQKDbBzcPWoTat52cdv+m6cJqS4AaxBoQlFAqzZvUg9t4OrSHMuh/PQHQP1w/WviUAJAB7ve91BYEqBcj+CAC0IEI8KWa7KOdyfia1y/E4si8jZsATF4pSQAF4N40Rh5cJDvhoQwmnoUJBB6C9Y9o/WDhUgtr4LgBEZz2eqf5/NlZPn/aK4FW9G7orZSorLeAszDJHjgT7C/gg/HjU40EGgn4RqO8Va9v+DAqOOB1o14vls2bSQKCZADrWFDtzlcQAPtL+k++RgKBRq1h8cvhRavlH9frlWo8KvW6H/qti7CcYnBDllpgDAV64MxPAHZMWAsPr6ADtVrNwBdbWz5C368fDwkc1+/vVashcDhJUmAdYH8hJphEZ7wFNNEGfTZYbNRw4Mxh67hiF50isFWt7iEH/yIcMlh0KWojeyR0YaxzHkegj75Xa449heuu1Xg0iq3WUO6JHTD/2WMKW0XLYNVtcvyKzlToqD0fgbsKYy6JLAAfPd5+gwRwEcO/s6OaGnuGwoVhgJ+lqIEih6g9UPMQeNmGAMBj1ycl+dptVMLyxfEIepYDEKggAx81YX8bLWVg9ICswVVnDgIcf2nyZUKSpV0EAuWt43HwUxiA10D6gpSZZrxu351NoNOG3acTgByModtulFt+En6XR4YCbkIlrFaRwbb5MKLjfJg8ZONUJ6sBtPsc69l4Zy2Fv5scIxSQQAWEULkor7kBe2pzEiQGqp1ZBNAGepI54Akwpp7VLwufYUAiABmE4UWJPWXgkj8grzBGBKME1EALG/ML10Q8wXD9u9nxbjfLAPXg2H7atVkExkfrMwj0FWkAn0ArgHutEXxjGGoJIYxuApjF2GMHeAgkaUHhajqBrsIg1NgAjntdtzeCX0uM4S6kCVRCYNDDz9NJwDOFGRzUEDpTCahIRhRLahIART1DBcjiJymk9gAJhMcl10zC2QtmkZGaSqCPKZYG34U+wES+Z8fT8JnBBBGc2cidcyeMMArtaQQ66Aa1ZhfmcrxZalWTBGq1WQwMAWRwUTJ6xDkN+iQ16EwhoM4xD1KUVZicw82nTkBtAoHdzB6QCPKkAgHugRi/B072DHhsuIwCzxZALILsHlgRBOyXPRTCyB6kCbS1kRVKwBzBoQtI4lPwNXsP4Chi1tR04+gwGvFITtoPUf2H8DneBxtUSUoghR8zyO6BJRBuBSZxMBk0+vn1iQTuRqb2I8gKog6exj44uQONNIHaeAmQCE7NSkivFErgXE0kAMkgGgziwB9ztyrVtA6WN3NPc+VGVgTvirnXueVwlMA9kzvBvOSVQQL9yQQoDhv6ARg2CLISKD44ODh4cLCZIfBuGd44yD3fSBMIWyzJJpZxaGaV1kInFQtpLvZ41gy6l61hEEYEcoAC6EYGiS0I4Y2n5UY5N0LAL/E5DCjOJp+cSpaddDQsrA5wzutaFbAEirjMp7nNzc3RHXhGAtgs5y6GBFgJ8BQYS0DZhlYTCahrz+M6qN2BLT9NYPPAjNzoMczZd5ZHCGwZlyhsZUumohInnY+QHUR9YT/opuLgJMxBrZEyRO/iN3J7KQKVDbMWtkRYUVQPJxGIpGdOgTkEpdZeigDuwFODkzaEOdJNGhsxvjGG5hhwVXttTabOoZP2BKYC65EdbAYl3xLgPUBNL/+LYJ6mCbwGSmWzB2kC/qWponH97FFZqrtTJGASQqMDvRQBiL2WHxzkSAS5YtoXFXOgm/jG8+XKCIEeezWum63WamvRDAkYO4SsgUCawe4/x24A2kGjHhsJHTQEOLLCWdce4SfKi4+nSYC2SnAckc8QYAa5NDzbYTyIr1P48Tm0EphF4Fx5xmcZHUAClkF4clIsFmEbNjeL4/DhiWWwxHvhyV+fPpnKRWyMjQ5IgVswXQf4FLAOJAgA/IlhYEfu9WZxOZdbLi6/zsWOCOD/AgJMgQnkYwngKXhUVpN1gOwARW+Sz+6ZzwmvwScGQwIHw7MfByOITwSQARM4a7qJiACO4UQJrKvYDgj2YWeVChM4OYkZxCIoPrD4D04sfhjjf/oEtSM0RBSZUn4E56uAdXc1SQKdBWmspQnIgjM/ywBPIzN4NrS+cTR2EuP7lkCeDZEwNwyQHU3yBd2BuQ2K7UCeCSQYhIm8HPfg+XPcgWQ0GOMnCECe3oRZqfIOcfFEZ3RFOkDVOdq34BRVKdbDMEwXCJYPHvwDxoNYAsYLmPKdjwQqRgKYI5v8cHI88Gd7lW7/WATkjWmmveFZTNVIqrlnSOBZrjoSkNvqIRPosQqQjaGAY3JE5Khrzgk8o4W98QTsKD5/9vvvz54Xh/AJG4RyQHwk0HRdGxWP1qqcPzOWSA1LA5cXoWUwnsLG8vJGdRI+b0SrlNDBbGbipHPjBctTYBQFQTkRYAbjKVTH4/MO4EuLagRNe4sj9MLkvKDbptw0EZWe2flmMRiHT8aQzQBbAQw4lW6/nJIZ0e0Y3wJSXpv3wzkY7I3CE/4xv56SX8MdwKqDWhipGTuj5QEuZQANislKF2ElJYS9+fHJEpAKuGQF6BSupuOhTHrusCWgmg7qLgSFowxSHPbiMQHfb5EkpckKxEhMnClQYI2MVFWwLUrsQZLC6KhURvFjApygx3YYqqXTSzRcHeKqFt6IlVphkkFlrzIDfQS/FdhKIc06mhlmCHQGOgJpeYLz04wIMoLIvGfwj33eCCMAisfxAkoPutPLdHAOuEZCDJpgwzcqWQZTBsMbfBQAaYA0NaqFzL2Jk6nUXuNx5Uo15Sanfhh+FXwSvzc0AnT7LDPXJs6Y2wplK5VcpWjNzcAfwQcjxDaA79NhZYX2zGI1VknwvpNtARWKtyrzMcjgt0ooQ74xoDvI6+y9Ufa+oL2gPdsjI+huvOTPwcD3Lb4f419yrRrsP2vAte535rmwuCZ0j2Ijdop+ZRdjm3ng4+UjPl8XYKUYo6ExGjCOQLcPPlGbOzOxSr6sF9aqFFz4M+GH+D3ygoGpOWEXxrhbqzGXVtCrptkdoC5ietB8tFvbxZAsjL2cQY6xrfArKXxUAMo1oPVNwm34+nzXdnxvqo1NbNpru91wSCE70vAbtP9unBNT/Xns3akz9uYYb8617ZQDBpiLvav4IVOojCWR3ItWnjs7XLot47m0vurMe3X7EKQlpbn1JK/0qPYI3IJPqY4dyRQ0pQqtVikw+8+9Pvit1UDNf3ntRMlbXziMa7Umxah+mkOCRyyJ1lnP9rcIKawyCXl+9RW35x20h6ZLDm1IM3hElS73cuPCijscdw5A+KXERQ3XyKnrLkpHYrMaGDrr6A+of4LuWsgzsl3Mty785FlIqEGrlY+7SqgqRkKEeVb16qDzlS0cDt1gkwyoiyAw3TJol+7lW5bFELuVP70cdjc1udcSPq/RAuhUZWy+JpaBsjIgRy6CQmHBgfHiPY4XL/I4zs6whwPGC/NrfGKhUAhY+qaHRE9pp5rSR8QM6BTDrCtLh0cfj2C8P3o/eeADHz9+XDrc2XEclj9EQXpKS9uUTqq+ovuTaOXDhw+HNJZg7mkMjgj/aIkehk99WIkguoL1O9/WSwb3/dJb+gzji6UwWQpHR/HqDf6XL/DJ32D/207nG7vp4B5XP3nyCzOwFFaOPhKJo/fmOx6AvnIYrx6J//LkiZ7RTje9nxA6p51fmAEKgTgsHS4BB/pKYCP6jqFIq//C+E7hO9r5uJ9UOkufkcJnXFYshqWVj7xmUgtY+tLK4XD1X2j5n5d2ZDRQ39fSST19Qjq/HeKqrBRYEsAD5XFooREdVw9PfjhcchYgDzyf2Vk7u6nVUavUIAoN5RGe8p2dlaXD8WNlBx9wsAfLE9DnrQf97g9o633YPocYiXtxuHbAfYJSnp8v4DiP+4o59kH7R9Zvnt7meRqbu/0B9ClTX5ftbiE8NLXc1Yy2khtv6DEMAWVBOZ0f19rdh8T92qPMme486H592Ftu+orj21F9rQbt9R/Z3N6FBmGFPY4U3mKWq62v5d5qjX90wP9X2At8pX743xegFECvuM9OWlnYV20kAqF3AVb/sPMz/sBhvb8Os+NfV1CXBQaOdLmAMR/pgML+azVwvubvPP4LH5/vJuluokEAAAAASUVORK5CYII=
flocke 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
gluecki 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
amor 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
eiko iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAABIFBMVEX1xxpfV2CSjpbwvyDezqmxlUHMrETe08A9PTc4L0BgTzlSTEd8dGx6dICAajyojT+9tKPwvyDwvyDwwB/xwh///7/s4McAAAD+10r++e8AAADo3MgqITLzxSjv5tb/uV3ouAKa1///mjz6x07r26/22HXP6ff/tMfpuQbp3Mn36+bxuwTvwB770T3WtETpuADo3Md4ZTu3mkH4xBXwwB6r3fzn28fquQbouAPpuQbvwB+54vrouAHwwCDwwCDo28fl2cX/qT/wwCDx2pLw3s/n3Mf//wA8MTTxwB7/x9Ps486upZbvvyDwwB7vwCBFODVdTjhsZlyIgXbFuqrOw7Hc0b7/rED3vyDvwSX//8xFQDpYU0lZUV13cn2agD+elYlF+tEHAAAAYHRSTlMi//9atP//yi7//zJC////d7jspd8EKQD//yP9//r+//z///7+////cDH/EPn//zNK//8SUP+yUJGtj//Qrslx2P9V/xKOAf80/w5kjHJq//87SIOWw/8SiwUwNP///1TjWDXrAAAFAUlEQVR42u2ah1LjSBCGTdhwOezdYXskeUAgnDA2Mo6AjcHAkpawu7Dp9v3f4nrkoDBWmGCrrkpdFIguVf+funtaY0uptZgtlQAkAAlAApAAJAAJQAKQACQACUACkAAkAP9zgN0S+V3aPYsH4KyFceksf4BxPh6ANgYAgIgLYBeUm02MD/IxlQASsLt2gA9KcTUhXPtak0DEBFAipYcskPSXWtCJrTgAMG7DYZ40IuRjsQDQg3nTWgBEv91qNRefgRaBIH2Am/E0YRsAmgAi0IiiyxB+WiJziB/gonkDjf8XxmUyCOsXCwUorbwpq2AYqzs7ahmT43J7UFoMgHlzSBTTHiM8f9ym5g5gXsO176Rn2g7koWPOF6D+J33tnjzU5wiQOsKB8hYCPjLnBXChhsqPspCaD8Agmj4hqM8DYFCOqA8E5bp8gBscWZ80wq1sgBu/teeXgxW5AB02fZgJ5WuZAHVWfTKVVuQBmKqaZjZVNaUBHHLoA8GhLIABl346XR7IAXhSOQFU9UkKwDOnPhB0ZACYZV59WAmmBIAOdwIgBc/iAE/sI4Dpxhh6Qp5OwN6dUqt4nZWacrdHE9yKApxRS0CvKYry7etvbu8LcH79VtOpFIgC1KkEvASp5Uxmye19pyhLmczySyoFdUEAegiSBCg/LP3iyvcecSpLyzUKoC0IQA8hZWw1igrsPM1ag1TYNnBmAix74U0AhWURmEIATS+ALaUodl86nN6VoA6EAK69ABVb6p2rBSdWYRzHIQBHVAkqlXNL6NeKY8nplVFlzivUfFCPRABKs8agRXDnWfH6j5b+rL2ZKQCQmnkf0Pf+HVVazx1vbBznRizg1GeO4wsBAOcY0nOW2SK5janl/M8KG0WRAcaRc7bWsQ3w0abKeQlClkEwwK1KRXaEnhIc05g2p5oXAOgEAqQ/eq9/JsC1AEArqATESZrQ1XozStARAHDdinTLwvYg1Fkhu/NU6BzaOvFIMDpCJlEowAlCm+7ojA4hgEP1BGmaKz5EZ3OQEhSGp5yrYAtpmYwzHERndEAT9hAq8AGskmDOcFvsDvW5gRCqcgH0yPU7w42jszjS+iapIhfAVH8Sbho9usPqiAwfQM8ONgq3xe4gi8g65OiBoX3943DO6BEdm6MgGmJfBQW3PgmCOBza+OBSHCDj/Z92FP0cGlqTACBgqM8OcCoVoMEOcCkRQEM9jnuBVIBqvADIfxUGADTQIlogAKCHFtECAQDylkHAGAq8F8iqQTGoAkEAVTSdbEZ3f319fd/gbMECH8Cn/jgFxvrUDJ4CNHj3hJNpbF28UTS6cNDlSMA/3JvSIRoXYBIMChGsZhjdrmG4EzDk3xVPi+AQsI/fbm97bn/7k0o5ugX1Pwlsy4NuiaC/vU3L74//ROrA8K9oqggFAjhSYNg9akybJWA7HPF7Qn8CL0DR2aDGiCVcP/zL6oIfQRH034YtgKqE5wUF5NMIxWIxZACE1T/iI5tT+GRT5BmAjVNZj+2qfeYbkxYl/dGfnP4NH1I0jUm+cSn34fXlEKGIaYBPgmhYWJP+/sCXx1dRGEAdPX7Oyn1/IDu2+8c+YfArhkauHa1eTU7PygHIuuzL1fsPaGSa00auD++vfnKfLx3Asp+Boo9c1n+1+vvDjFNllCDra6/vH75/f7j/7H+GrCbMcpn094gkS4u9zickmrxdnwAkAE77D90yJjOVsUHYAAAAAElFTkSuQmCC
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
            android:text="Pocket öffnen, um das Widget einzurichten"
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
  for z in s:20:16 m:28:22 l:40:32 f:46:38; do
    IFS=: read -r n vh mx <<< "$z"
    if [ "$n" = f ] && [ "$o" = v ]; then continue; fi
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
        android:layout_height="wrap_content"
        android:includeFontPadding="false"
        android:maxLines="3"
        android:textColor="@color/widget_sub"
        android:textSize="12sp" />
    <TextView
        android:id="@+id/wv"
        android:layout_width="match_parent"
        android:layout_height="${vh}dp"
        android:autoSizeMaxTextSize="${mx}sp"
        android:autoSizeMinTextSize="11sp"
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
    android:autoSizeMinTextSize="11sp"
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
for o in v h w; do
  if [ "$o" = w ]; then PW='android:layout_width="wrap_content" android:layout_height="match_parent" android:layout_marginLeft="3dp" android:layout_marginRight="3dp"'; elif [ "$o" = v ]; then PW='android:layout_width="match_parent" android:layout_height="wrap_content"'; else PW='android:layout_width="0dp" android:layout_weight="1" android:layout_height="match_parent" android:layout_marginLeft="3dp" android:layout_marginRight="3dp"'; fi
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
pixel|FFEFEAE1|FF5D4B37|335D4B37|FF2A251E|FFE6CFA8|29E6CFA8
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
rcv='        <receiver android:name=".GeldWidget" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info" />\n        </receiver>\n'
# je Größe ein eigener Typ (Liste wie GW_SIZES)
rcv+=''.join('        <receiver android:name=".GW%s" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info_%s" />\n        </receiver>\n'%(z,z) for z in '11 21 12 31 22 41 13 32 42 23 43 33 14 24 34 44 51 52 53 54'.split())+'        <provider android:name=".ApkProvider" android:authorities="${applicationId}.geldapk" android:exported="false" android:grantUriPermissions="true">\n            <meta-data android:name="android.support.FILE_PROVIDER_PATHS" android:resource="@xml/geld_apk_paths" />\n        </provider>\n    </application>'
if 'GeldWidget' not in s:
    assert s.count('</application>')==1
    s=s.replace('</application>', rcv)
# Welche App ist der Startbildschirm? (für das Raster in der Widget-Vorschau)
if '<queries>' not in s:
    s=s.replace('</manifest>','    <queries>\n        <intent>\n            <action android:name="android.intent.action.MAIN" />\n            <category android:name="android.intent.category.HOME" />\n        </intent>\n    </queries>\n</manifest>')
open(p,'w',encoding='utf-8').write(s)
print('Widget im Manifest angemeldet')
PY

# Vibration erlauben
sed -i 's#</manifest>#    <uses-permission android:name="android.permission.VIBRATE" />\n    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />\n    <uses-permission android:name="android.permission.SCHEDULE_EXACT_ALARM" />\n    <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />\n    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />\n    <uses-permission android:name="android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS" />\n</manifest>#' android/app/src/main/AndroidManifest.xml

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
N=${GELD_NR:-${GITHUB_RUN_NUMBER:-1}}
VNM=$(sed -nE "s/.*[^A-Za-z]VN='([0-9.]+)'.*/\\1/p" index.html | head -1); [ -n "$VNM" ] || VNM=1.1
# Beta (GELD_BETA=1, siehe Workflow): Nummer liegt zwischen dieser und der nächsten Vollversion, damit beide sich gegenseitig ablösen können
VC=$((N * 10 + ${GELD_BETA:-0} * 5)); BN=$(sed -nE "s/.*const BETA=([0-9]+);.*/\\1/p" index.html | head -1); VX="$VNM.$N"; [ "${BN:-0}" -gt 0 ] && VX="$VNM-beta$BN.$N"
sed -i -E "s/versionCode [0-9]+/versionCode $VC/; s/versionName \"[^\"]*\"/versionName \"$VX\"/" android/app/build.gradle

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
