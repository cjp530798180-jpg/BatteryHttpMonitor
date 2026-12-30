#!/usr/bin/env bash
set -euo pipefail
P="${1:?project directory required}"
SRC="$P/app/src/main/java/com/example/batteryhttpmonitor"
MAN="$P/app/src/main/AndroidManifest.xml"

# Export the boot receiver so Android can deliver BOOT_COMPLETED.
sed -i 's/android:name=".BootReceiver"\([[:space:]]*\)android:enabled="true"\([[:space:]]*\)android:exported="false"/android:name=".BootReceiver"\1android:enabled="true"\2android:exported="true"/' "$MAN"

# Keep settings reachable from the persistent foreground-service notification.
python3 - "$SRC/BatteryMonitorService.java" <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1]); s=p.read_text()
s=s.replace('.setContentIntent(pi);', '.setContentIntent(pi)\n         .addAction(android.R.drawable.ic_menu_preferences, "打开设置", pi);')
p.write_text(s)
PY

cat > "$SRC/MainActivity.java" <<'JAVA'
package com.example.batteryhttpmonitor;

import android.Manifest;
import android.app.Activity;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.view.ViewGroup;
import android.widget.*;
 
public class MainActivity extends Activity {
    private EditText thresholdInput, urlInput;
    private CheckBox hideIconCheck;
    private android.content.SharedPreferences prefs;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        prefs = getSharedPreferences(BatteryMonitorService.PREFS, MODE_PRIVATE);
        buildUi();
        if (!prefs.getBoolean("monitor_initialized", false)) {
            prefs.edit().putBoolean("monitor_initialized", true).putBoolean("monitor_enabled", true).apply();
        }
        if (prefs.getBoolean("monitor_enabled", true)) startAutomatically();
    }

    private void buildUi() {
        int pad=(int)(18*getResources().getDisplayMetrics().density);
        LinearLayout page=new LinearLayout(this); page.setOrientation(1); page.setPadding(pad,pad,pad,pad);
        page.setLayoutParams(new ViewGroup.LayoutParams(-1,-2));
        TextView title=new TextView(this); title.setText("电量 HTTP 监控"); title.setTextSize(24); page.addView(title);
        TextView desc=new TextView(this); desc.setText("监控自动运行。手机重启后会尝试自动恢复，无需手动启动。电量从阈值以上下降到阈值及以下时发送一次 GET；重新高于阈值后再次布防。"); page.addView(desc);
        addLabel(page,"触发阈值（1–100%）");
        thresholdInput=new EditText(this); thresholdInput.setSingleLine(true); thresholdInput.setInputType(2);
        thresholdInput.setText(String.valueOf(prefs.getInt("threshold",20))); page.addView(thresholdInput);
        addLabel(page,"HTTP GET 地址（支持变量）");
        urlInput=new EditText(this); urlInput.setMinLines(2); urlInput.setText(prefs.getString("url","http://192.168.50.1/cm?cmnd=Power%20On"));
        urlInput.setHint("https://example.com/battery?level={battery}&charging={charging}"); page.addView(urlInput);
        TextView vars=new TextView(this); vars.setText("变量：{battery} 当前电量；{charging} 充电状态；{threshold} 阈值；{direction} 触发方向。"); page.addView(vars);
        hideIconCheck=new CheckBox(this); hideIconCheck.setText("隐藏桌面图标（隐藏后从常驻通知的“打开设置”进入）");
        hideIconCheck.setChecked(prefs.getBoolean("hide_icon",false)); page.addView(hideIconCheck);
        Button save=new Button(this); save.setText("保存设置并自动运行"); save.setOnClickListener(v->saveSettings()); page.addView(save);
        TextView note=new TextView(this); note.setPadding(0,pad,0,0);
        note.setText("监控状态显示在通知栏。隐藏图标后，请保留常驻通知，点击“打开设置”即可回来。OPPO ColorOS 还需允许应用自启动，并将电池管理设为允许后台运行/不限制。系统省电策略仍可能影响开机恢复。局域网 HTTP 仅用于可信网络，公网建议 HTTPS。");
        page.addView(note); ScrollView scroll=new ScrollView(this); scroll.addView(page); setContentView(scroll);
    }

    private void addLabel(LinearLayout page,String text){TextView v=new TextView(this);v.setText(text);v.setPadding(0,18,0,4);page.addView(v);}

    private boolean saveSettings(){
        try{
            int threshold=Integer.parseInt(thresholdInput.getText().toString().trim());
            if(threshold<1||threshold>100)throw new NumberFormatException();
            String url=urlInput.getText().toString().trim();
            if(!url.startsWith("http://")&&!url.startsWith("https://")){Toast.makeText(this,"地址必须以 http:// 或 https:// 开头",Toast.LENGTH_LONG).show();return false;}
            boolean hide=hideIconCheck.isChecked();
            prefs.edit().putInt("threshold",threshold).putString("url",url).putBoolean("hide_icon",hide)
                .putBoolean("monitor_enabled",true).putBoolean("monitor_initialized",true).apply();
            ComponentName alias=new ComponentName(this,getPackageName()+".LauncherAlias");
            getPackageManager().setComponentEnabledSetting(alias,hide?PackageManager.COMPONENT_ENABLED_STATE_DISABLED:PackageManager.COMPONENT_ENABLED_STATE_ENABLED,PackageManager.DONT_KILL_APP);
            Toast.makeText(this,hide?"设置已保存，监控已运行；请从常驻通知打开设置":"设置已保存，后台监控已自动启动",Toast.LENGTH_LONG).show();
            startAutomatically(); return true;
        }catch(NumberFormatException e){Toast.makeText(this,"阈值请输入 1–100 的整数",Toast.LENGTH_LONG).show();return false;}
    }

    private void startAutomatically(){
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},100);
        try{Intent i=new Intent(this,BatteryMonitorService.class);if(Build.VERSION.SDK_INT>=26)startForegroundService(i);else startService(i);}
        catch(Exception e){Toast.makeText(this,"后台监控启动失败："+e.getMessage(),Toast.LENGTH_LONG).show();}
    }
}
JAVA

# Safer notification and launcher recovery handling for Android 8-14.
python3 - "$MAN" "$SRC/MainActivity.java" "$SRC/BatteryMonitorService.java" <<'PY'
from pathlib import Path
import sys
man, activity, service = map(Path, sys.argv[1:])
m=man.read_text()
if 'android:name=".LauncherAliasV2"' not in m:
    alias = '''
        <activity-alias
            android:name=".LauncherAliasV2"
            android:targetActivity=".MainActivity"
            android:label="电量 HTTP 监控"
            android:enabled="true"
            android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity-alias>
'''
    m=m.replace('        <service', alias+'        <service')
man.write_text(m)

a=activity.read_text()
# Always migrate to a fresh launcher alias so an older disabled alias cannot strand the user after updating.
a=a.replace('        buildUi();', '''        buildUi();
        ComponentName oldAlias = new ComponentName(this, getPackageName()+".LauncherAlias");
        getPackageManager().setComponentEnabledSetting(oldAlias, PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP);''')
a=a.replace('getPackageName()+".LauncherAlias"', 'getPackageName()+".LauncherAliasV2"')
# Do not hide the only launcher entry unless Android notifications are permitted.
a=a.replace('''            boolean hide=hideIconCheck.isChecked();
            prefs.edit()''','''            boolean hide=hideIconCheck.isChecked();
            if (hide && (!getSystemService(android.app.NotificationManager.class).areNotificationsEnabled()
                    || (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED))) {
                Toast.makeText(this,"请先允许通知，再隐藏桌面图标；否则无法从通知返回设置",Toast.LENGTH_LONG).show();
                return false;
            }
            prefs.edit()''')
a=a.replace('''    private void startAutomatically(){
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},100);
        try{Intent i=new Intent(this,BatteryMonitorService.class);if(Build.VERSION.SDK_INT>=26)startForegroundService(i);else startService(i);}
        catch(Exception e){Toast.makeText(this,"后台监控启动失败："+e.getMessage(),Toast.LENGTH_LONG).show();}
    }''','''    private void startAutomatically(){
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},100);
            return;
        }
        try {
            Intent i=new Intent(this,BatteryMonitorService.class);
            if(Build.VERSION.SDK_INT>=26) startForegroundService(i); else startService(i);
        } catch(Exception e) {
            Toast.makeText(this,"后台监控启动失败："+e.getMessage(),Toast.LENGTH_LONG).show();
        }
    }

    @Override public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(requestCode, permissions, results);
        if(requestCode==100 && results.length>0 && results[0]==PackageManager.PERMISSION_GRANTED) {
            startAutomatically();
        } else if(requestCode==100) {
            Toast.makeText(this,"未允许通知，后台监控通知无法正常显示；请在系统设置中允许通知",Toast.LENGTH_LONG).show();
        }
    }''')
activity.write_text(a)

s=service.read_text()
s=s.replace('private static final String CHANNEL = "battery_monitor";','private static final String CHANNEL = "battery_monitor_v2";')
s=s.replace('NotificationManager.IMPORTANCE_LOW','NotificationManager.IMPORTANCE_DEFAULT')
s=s.replace('.setOngoing(true)', '.setOngoing(true)\n         .setPriority(Notification.PRIORITY_DEFAULT)')
service.write_text(s)
PY

# Install as a separate repair build so the previous APK and its saved settings remain untouched.
python3 - "$P/app/build.gradle" <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1]); s=p.read_text()
if "applicationIdSuffix" not in s:
    s=s.replace("defaultConfig {", "defaultConfig {\\n        applicationIdSuffix '.repair'")
p.write_text(s)
PY
