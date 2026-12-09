// The one Java file in mojo-ui. It belongs to the framework, never to an app: Android only
// calls Java objects back (listeners, adapters, frame callbacks), so this Activity forwards
// every callback to Mojo (libmojoui.so, mojoui/hosts/android.mojo), which builds the views.
package dev.mojoui;

import android.Manifest;
import android.app.ActionBar;
import android.app.Activity;
import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.content.pm.PackageManager;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.BitmapDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.LayerDrawable;
import android.graphics.drawable.RippleDrawable;
import android.text.TextUtils;
import android.util.TypedValue;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.os.Build;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.text.Editable;
import android.text.TextWatcher;
import android.util.Log;
import android.view.*;
import android.widget.*;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.SocketTimeoutException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

public final class MojoActivity extends Activity implements View.OnClickListener, View.OnTouchListener,
        CompoundButton.OnCheckedChangeListener, RadioGroup.OnCheckedChangeListener, SeekBar.OnSeekBarChangeListener,
        AdapterView.OnItemSelectedListener, AdapterView.OnItemClickListener, TextView.OnEditorActionListener,
        Choreographer.FrameCallback {
    static { System.loadLibrary("mojoui"); }

    public boolean quiet;  // true while Mojo changes the views itself: their callbacks aren't the user
    private long host;

    static native long create(MojoActivity activity);
    static native void event(long host, int view, int kind, String text, int number);
    static native void touch(long host, int view, int action, float x, float y, float x2, float y2, int pointers);
    static native void frame(long host, long nanos);
    static native String row(long host, int view, int index);
    static native void destroy(long host);
    static native long effects(long host);  // runs the runtime's due effects (HTTP replies, App.every ticks): µs to the next, -1 none
    static native long wakeIn(long host);   // µs until the runtime next needs a turn, -1 none (goal 84)
    static native void answer(long host, int msg, String text, int number);  // a system ask answered (goal 89: locate)
    static native void appearance(long host, boolean dark);  // the system switched light/dark (goal 91: uiMode is in configChanges)

    // The runtime's effects on the main looper, as UIKit's effectsDue: (goal 84, D-9007): after every call into Mojo that may
    // have asked for a request or a timer, one delayed run is set for when it's due (an earlier need replaces a later one)
    private final Handler fx = new Handler(Looper.getMainLooper());
    private long fxAt = -1;  // uptimeMillis the run is set for, -1 none
    private final Runnable fxRun = new Runnable() { public void run() { fxAt = -1; if (host != 0) later(effects(host)); } };
    private void later(long micros) {
        if (micros < 0 || host == 0) return;
        long at = SystemClock.uptimeMillis() + (micros + 999) / 1000;  // (rounded up: never before it's due)
        if (fxAt >= 0 && fxAt <= at) return;
        fx.removeCallbacks(fxRun);
        fxAt = at;
        fx.postAtTime(fxRun, at);
    }
    private void soon() { if (host != 0) later(wakeIn(host)); }

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        // (goal 89) mojoui.devicefile.data_dir reads XDG_DATA_HOME: the app's own files folder (kept, backed up), not the
        // cache that TMPDIR names (the system may clear it)
        try { android.system.Os.setenv("XDG_DATA_HOME", getFilesDir().getAbsolutePath(), true); } catch (Exception e) { Log.w(TAG, "no XDG_DATA_HOME: " + e); }
        host = create(this);
        soon();
    }
    @Override public void onConfigurationChanged(Configuration c) {
        super.onConfigurationChanged(c);
        if (host != 0) { appearance(host, isDark()); soon(); }
    }
    @Override protected void onDestroy() { fx.removeCallbacks(fxRun); fx.removeCallbacks(locateTimeout); destroy(host); host = 0; super.onDestroy(); }

    // kind: 0 tap, 1 on/off, 2 choice, 3 slider, 4 row tap, 5 Return, 6 typing
    public void onClick(View v) { if (!quiet) { event(host, v.getId(), 0, null, 0); soon(); } }
    public void onCheckedChanged(CompoundButton v, boolean on) { if (!quiet) { event(host, v.getId(), 1, null, on ? 1 : 0); soon(); } }
    public void onCheckedChanged(RadioGroup g, int id) {
        if (!quiet && id != View.NO_ID) { event(host, g.getId(), 2, null, g.indexOfChild(g.findViewById(id))); soon(); }
    }
    public void onProgressChanged(SeekBar s, int value, boolean user) { if (!quiet && user) { event(host, s.getId(), 3, null, value); soon(); } }
    public void onStartTrackingTouch(SeekBar s) {}
    public void onStopTrackingTouch(SeekBar s) {}
    public void onItemSelected(AdapterView<?> a, View v, int at, long id) { if (!quiet) { event(host, a.getId(), 2, null, at); soon(); } }
    public void onNothingSelected(AdapterView<?> a) {}
    public void onItemClick(AdapterView<?> a, View v, int at, long id) { if (!quiet) { event(host, a.getId(), 4, null, at); soon(); } }
    public boolean onEditorAction(TextView v, int action, KeyEvent e) {
        if (!quiet && (e == null || e.getAction() == KeyEvent.ACTION_DOWN)) { event(host, v.getId(), 5, v.getText().toString(), 0); soon(); }
        return true;
    }
    public boolean onTouch(View v, MotionEvent e) {  // a canvas owns its gestures (no scrolling parent steals them), except a
        // Canvas(taps=True) (goal 92, tagged "taps"): a vertical drag over it is the ScrollView's, which sends ACTION_CANCEL here
        if (e.getActionMasked() == MotionEvent.ACTION_DOWN && !"taps".equals(v.getTag())) v.getParent().requestDisallowInterceptTouchEvent(true);
        boolean two = e.getPointerCount() > 1;
        touch(host, v.getId(), e.getActionMasked(), e.getX(0), e.getY(0), two ? e.getX(1) : 0, two ? e.getY(1) : 0, e.getPointerCount());
        soon();
        return true;
    }
    public void doFrame(long nanos) { frame(host, nanos); soon(); }

    public TextWatcher typing(final int view) {
        return new TextWatcher() {
            public void beforeTextChanged(CharSequence s, int a, int b, int c) {}
            public void onTextChanged(CharSequence s, int a, int b, int c) {}
            public void afterTextChanged(Editable s) { if (!quiet) { event(host, view, 6, s.toString(), 0); soon(); } }
        };
    }

    public BaseAdapter rows(final int view, final int count) {  // a long list asks Mojo only for rows on screen
        return new BaseAdapter() {
            public int getCount() { return count; }
            public Object getItem(int i) { return null; }
            public long getItemId(int i) { return i; }
            public View getView(int i, View old, ViewGroup parent) {
                TextView t = old instanceof TextView ? (TextView) old : new TextView(MojoActivity.this);
                int pad = (int) (14 * getResources().getDisplayMetrics().density);
                t.setPadding(pad, pad, pad, pad);
                t.setText(row(host, view, i));
                return t;
            }
        };
    }

    // ---------- goal 89: native phone abilities (mojoui.systemask: haptic, locate; mojoui.http_android: https) ----------

    static final String TAG = "mojoui";

    /** sys.haptic(style): the view's own haptic feedback (no permission needed), or the vibrator's predefined effect when the
     *  view's is refused. Logged as `HAPTIC: <style> view=<performed> vibrator=<has one>` (checks read it; an emulator has no
     *  motor, so nothing is felt there). */
    public void haptic(String style) {
        int c;
        int effect;
        switch (style) {
            case "heavy": c = HapticFeedbackConstants.LONG_PRESS; effect = VibrationEffect.EFFECT_HEAVY_CLICK; break;
            case "medium": c = HapticFeedbackConstants.VIRTUAL_KEY; effect = VibrationEffect.EFFECT_CLICK; break;
            case "success": c = Build.VERSION.SDK_INT >= 30 ? HapticFeedbackConstants.CONFIRM : HapticFeedbackConstants.VIRTUAL_KEY; effect = VibrationEffect.EFFECT_CLICK; break;
            case "warning": case "error": c = Build.VERSION.SDK_INT >= 30 ? HapticFeedbackConstants.REJECT : HapticFeedbackConstants.LONG_PRESS; effect = VibrationEffect.EFFECT_DOUBLE_CLICK; break;
            default: c = HapticFeedbackConstants.KEYBOARD_TAP; effect = VibrationEffect.EFFECT_TICK; break;
        }
        boolean done = getWindow().getDecorView().performHapticFeedback(c);
        Vibrator v = getSystemService(Vibrator.class);
        boolean motor = v != null && v.hasVibrator();
        if (!done && motor) {
            try { v.vibrate(VibrationEffect.createPredefined(effect)); } catch (SecurityException e) { Log.w(TAG, "HAPTIC: no VIBRATE permission"); }
        }
        Log.i(TAG, "HAPTIC: " + style + " view=" + done + " vibrator=" + motor);
    }

    /** sys.locate(msg): one fix from LocationManager, answered with answer(msg, "lat,lon,acc", 1) or (why not, 0). The
     *  permission is asked at run time when it isn't granted (onRequestPermissionsResult carries on); GPS, then network;
     *  a provider's current fix within 20 s, else the freshest last-known one, else why not. One ask at a time: a newer one
     *  takes over and the waiting one hears so. */
    private int locateMsg = 0;
    private int locateSeq = 0;  // (each ask's own number: a superseded ask's late callback never answers a newer one)
    private CancellationSignal locateCancel;
    private LocationListener locateListener;  // (API 29's requestSingleUpdate: removed when the ask ends)
    private final Runnable locateTimeout = new Runnable() { public void run() { gaveUp(); } };
    static final int LOCATE_REQUEST = 89;
    static final long LOCATE_MS = 20000;
    static final long LAST_KNOWN_MAX_MS = 10 * 60 * 1000;  // (an older last-known fix isn't "where you are")

    public void locate(int msg) {
        if (locateMsg != 0) located(null, "another location ask took over");
        locateMsg = msg;
        Log.i(TAG, "LOCATE: asked");
        if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED
                && checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            Log.i(TAG, "LOCATE: asking for the permission");
            fx.removeCallbacks(locateTimeout);  // (the 20 s promise holds while the dialog waits, too: review round 2)
            fx.postDelayed(locateTimeout, LOCATE_MS);
            requestPermissions(new String[] { Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION }, LOCATE_REQUEST);
            return;
        }
        fix();
    }

    @Override public void onRequestPermissionsResult(int code, String[] perms, int[] results) {
        if (code == NOTIFY_REQUEST) {  // (goal 92: the reminders' permission: the alarms are set already; the answers held for it go now)
            final boolean ok = results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED;
            final java.util.ArrayList<Integer> held = new java.util.ArrayList<>(notifyHeld);
            notifyHeld.clear();
            notifyWaiting = false;
            final String text = ok && shows(this) ? "scheduled" : NOTIFY_OFF;
            Log.i(TAG, "NOTIFY: permission " + (ok ? "granted" : "refused") + " answers=" + held.size());
            fx.post(() -> { for (int m : held) if (host != 0) answer(host, m, text, ok ? 1 : 0); soon(); });
            return;
        }
        if (code != LOCATE_REQUEST || locateMsg == 0) return;
        boolean any = false;
        for (int r : results) any |= r == PackageManager.PERMISSION_GRANTED;
        if (any) fix(); else located(null, "location permission denied");
    }

    private Location lastKnown(LocationManager lm) {
        Location best = null;
        for (String p : new String[] { LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER, LocationManager.PASSIVE_PROVIDER }) {
            try {
                Location l = lm.getLastKnownLocation(p);
                boolean fresh = l != null && (SystemClock.elapsedRealtimeNanos() - l.getElapsedRealtimeNanos()) / 1000000 <= LAST_KNOWN_MAX_MS;
                if (fresh && (best == null || l.getElapsedRealtimeNanos() > best.getElapsedRealtimeNanos())) best = l;
            } catch (SecurityException | IllegalArgumentException e) { /* that provider isn't ours to read */ }
        }
        return best;
    }

    private void fix() {
        LocationManager lm = getSystemService(LocationManager.class);
        if (lm == null) { located(null, "no location service"); return; }
        String provider = lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ? LocationManager.GPS_PROVIDER
                : lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) ? LocationManager.NETWORK_PROVIDER : null;
        if (provider == null) {
            Location last = lastKnown(lm);
            if (last != null) located(last, null); else located(null, "location is turned off");
            return;
        }
        final int asked = ++locateSeq;
        fx.removeCallbacks(locateTimeout);
        fx.postDelayed(locateTimeout, LOCATE_MS);
        try {
            if (Build.VERSION.SDK_INT >= 30) {
                locateCancel = new CancellationSignal();
                lm.getCurrentLocation(provider, locateCancel, getMainExecutor(), l -> { if (asked == locateSeq && locateMsg != 0) gotFix(l); });
            } else {
                locateListener = new LocationListener() {  // (all four methods: API 29 has no defaults)
                    public void onLocationChanged(Location l) { if (asked == locateSeq && locateMsg != 0) gotFix(l); }
                    public void onStatusChanged(String p, int s, Bundle b) {}
                    public void onProviderEnabled(String p) {}
                    public void onProviderDisabled(String p) {}
                };
                lm.requestSingleUpdate(provider, locateListener, Looper.getMainLooper());
            }
        } catch (SecurityException e) {
            located(null, "location permission denied");
        }
    }

    private void gotFix(Location l) {
        if (l != null) { located(l, null); return; }
        LocationManager lm = getSystemService(LocationManager.class);
        Location last = lm != null ? lastKnown(lm) : null;
        if (last != null) located(last, null); else located(null, "no location fix");
    }

    private void gaveUp() {
        if (locateMsg == 0) return;
        LocationManager lm = getSystemService(LocationManager.class);
        Location last = lm != null ? lastKnown(lm) : null;
        if (last != null) located(last, null); else located(null, "no location fix within " + (LOCATE_MS / 1000) + " s");
    }

    /** The ask ends: its request cancelled, its listener removed, and the answer posted to the looper, never given inline
     *  (locate() may end an ask while Mojo is still applying the change that asked: no re-entry into the host). */
    private void located(Location l, String why) {
        final int msg = locateMsg;
        locateMsg = 0;
        locateSeq++;
        if (locateCancel != null) locateCancel.cancel();
        locateCancel = null;
        if (locateListener != null) {
            LocationManager lm = getSystemService(LocationManager.class);
            if (lm != null) lm.removeUpdates(locateListener);
            locateListener = null;
        }
        fx.removeCallbacks(locateTimeout);
        if (msg == 0) return;
        final String text;
        final int ok;
        if (l != null) {
            text = String.format(Locale.ROOT, "%.6f,%.6f,%.1f", l.getLatitude(), l.getLongitude(), l.hasAccuracy() ? l.getAccuracy() : 0f);
            ok = 1;
            Log.i(TAG, "LOCATE: fix " + l.getProvider() + " " + text);
        } else {
            text = why;
            ok = 0;
            Log.i(TAG, "LOCATE: failed " + why);
        }
        fx.post(() -> { if (host != 0) { answer(host, msg, text, ok); soon(); } });
    }

    /** mojoui.http_android's transport (goal 89): one request on the caller's thread (a Mojo worker attached to the VM,
     *  never the UI thread) through the OS's HttpURLConnection: its TLS, certificate store and proxies. The whole exchange
     *  within timeoutMs (a timer disconnects at the deadline). The reply in the wire format http_android.decode_reply reads:
     *  "MOJOHTTP 1\n<status>\n<why not>\n<name>: <value>\n…\n\n<body>". */
    static final ScheduledExecutorService deadlines = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "mojoui-http-deadline");
        t.setDaemon(true);
        return t;
    });

    static byte[] http(String method, String url, String headers, byte[] body, int timeoutMs) {
        int status = 0;
        String why = "";
        StringBuilder head = new StringBuilder();
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        HttpURLConnection c = null;
        final AtomicBoolean late = new AtomicBoolean(false);
        final AtomicBoolean settled = new AtomicBoolean(false);  // (the reply read, or the deadline hit: whichever is first wins)
        ScheduledFuture<?> deadline = null;
        try {
            c = (HttpURLConnection) new URL(url).openConnection();
            final HttpURLConnection cc = c;
            deadline = deadlines.schedule(() -> { if (settled.compareAndSet(false, true)) { late.set(true); cc.disconnect(); } }, timeoutMs, TimeUnit.MILLISECONDS);
            c.setConnectTimeout(timeoutMs);
            c.setReadTimeout(timeoutMs);
            c.setUseCaches(false);
            c.setInstanceFollowRedirects(true);
            c.setRequestMethod(method);
            String[] h = headers.split("\n", -1);
            for (int i = 0; i + 1 < h.length; i += 2) c.setRequestProperty(h[i], h[i + 1]);
            if (body != null && body.length > 0) {
                if (method.equals("GET") || method.equals("HEAD"))  // (setDoOutput would quietly make it a POST)
                    throw new IllegalArgumentException("a " + method + " request can't carry a body");
                c.setDoOutput(true);
                c.setFixedLengthStreamingMode(body.length);
                try (OutputStream o = c.getOutputStream()) { o.write(body); }
            }
            status = c.getResponseCode();
            for (Map.Entry<String, List<String>> e : c.getHeaderFields().entrySet()) {
                if (e.getKey() == null) continue;  // (the status line)
                head.append(e.getKey().toLowerCase(Locale.ROOT)).append(": ").append(oneLine(String.join(", ", e.getValue()))).append('\n');
            }
            InputStream in = status >= 400 ? c.getErrorStream() : c.getInputStream();
            if (in != null) {
                byte[] buf = new byte[16384];
                int n;
                while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                in.close();
            }
            settled.compareAndSet(false, true);  // (read in time: a deadline firing now changes nothing)
        } catch (SocketTimeoutException e) {
            status = 0;
            why = "timed out after " + timeoutMs + " ms";
        } catch (Exception e) {
            status = 0;
            why = late.get() ? "timed out after " + timeoutMs + " ms" : e.getClass().getSimpleName() + (e.getMessage() != null ? ": " + e.getMessage() : "");
        } finally {
            if (deadline != null) deadline.cancel(false);
            if (c != null) c.disconnect();
        }
        if (status != 0 && late.get()) { status = 0; why = "timed out after " + timeoutMs + " ms"; }
        if (status == 0) { head.setLength(0); out.reset(); }
        byte[] top = ("MOJOHTTP 1\n" + status + "\n" + oneLine(why) + "\n" + head + "\n").getBytes(StandardCharsets.UTF_8);
        byte[] rest = out.toByteArray();
        byte[] all = new byte[top.length + rest.length];
        System.arraycopy(top, 0, all, 0, top.length);
        System.arraycopy(rest, 0, all, top.length, rest.length);
        return all;
    }


    // ---------- the theme's look on Android (goal 91): Mojo picks every value from the theme's Look; these apply them ----------

    /** The system is in dark mode. */
    public boolean isDark() {
        return (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
    }

    private float px(float dp) { return TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, dp, getResources().getDisplayMetrics()); }

    /** A themed window: no action bar, the page colour behind everything (the system bars included), their icons dark on a light page. */
    public void chrome(int page, boolean lightPage) {
        ActionBar bar = getActionBar();
        if (bar != null) bar.hide();
        getWindow().getDecorView().setBackgroundColor(page);
        if (Build.VERSION.SDK_INT >= 30) {
            WindowInsetsController c = getWindow().getInsetsController();
            int both = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
            if (c != null) c.setSystemBarsAppearance(lightPage ? both : 0, both);
        }
    }

    private final HashMap<String, Typeface> faces = new HashMap<>();

    /** The theme's font at a weight: a face bundled in the APK's assets/fonts (Inter 400/500/600, JetBrains Mono 400/700), else the system's sans at that weight. */
    public Typeface face(String family, int weight) {
        String key = family + "@" + weight;
        Typeface t = faces.get(key);
        if (t != null) return t;
        String file = null;
        if (family.equals("Inter")) file = weight >= 600 ? "Inter-SemiBold.ttf" : (weight >= 500 ? "Inter-Medium.ttf" : "Inter-Regular.ttf");
        else if (family.equals("JetBrains Mono")) file = weight >= 600 ? "JetBrainsMono-Bold.ttf" : "JetBrainsMono-Regular.ttf";
        else if (family.equals("Geist")) file = "Geist-Variable.ttf";
        else if (family.equals("Geist Mono")) file = "GeistMono-Variable.ttf";
        try { if (file != null) t = Typeface.createFromAsset(getAssets(), "fonts/" + file); } catch (Exception e) { Log.w(TAG, "no font " + file + ": " + e); }
        if (t != null && file.contains("Variable") && Build.VERSION.SDK_INT >= 28) t = Typeface.create(t, weight, false);
        if (t == null) t = Build.VERSION.SDK_INT >= 28 ? Typeface.create(Typeface.SANS_SERIF, weight, false) : (weight >= 600 ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
        if (t != null && weight >= 700 && family.equals("Inter")) t = Typeface.create(t, Typeface.BOLD);  // (no Inter Bold bundled: SemiBold made bolder)
        faces.put(key, t);
        return t;
    }

    /** Words in the theme's type: face, size (dp, as iOS points), ink, letter spacing (dp), one line or wrapping, gravity. */
    public void styleText(TextView t, String family, int weight, float size, int ink, float tracking, boolean oneLine, int gravity) {
        t.setTypeface(face(family, weight));
        t.setTextSize(TypedValue.COMPLEX_UNIT_DIP, size);
        t.setTextColor(ink);
        t.setLetterSpacing(size > 0 ? tracking / size : 0);
        t.setIncludeFontPadding(false);
        t.setLineSpacing(0, 1.15f);
        if (oneLine) { t.setMaxLines(1); t.setEllipsize(TextUtils.TruncateAt.END); }
        t.setGravity(gravity);
    }

    private GradientDrawable shape(int fill, float radius, int ring, float ringW, boolean dashed) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(fill);
        g.setCornerRadius(px(radius));  // (GradientDrawable clamps a pill's 999 to half the view's height)
        if (ring != 0 && ringW > 0) {
            if (dashed) g.setStroke((int) Math.max(1, px(ringW)), ring, px(6), px(4));
            else g.setStroke((int) Math.max(1, px(ringW)), ring);
        }
        return g;
    }

    /** A role's box on a view: fill, corners, ring or outline, one soft shadow (elevation in the shadow's colour), hairlines along its top or bottom. */
    public void paintBox(View v, int fill, float radius, int ring, float ringW, boolean dashed, float elevation, int shadow, int lineTop, int lineBottom) {
        Drawable bg = shape(fill, radius, ring, ringW, dashed);
        if (lineTop != 0 || lineBottom != 0) {  // (one layer per hairline, its own edge's height: a tab bar's top rule, a row's bottom rule)
            int hair = (int) Math.max(1, px(1) / 2);
            java.util.ArrayList<Drawable> layers = new java.util.ArrayList<>();
            layers.add(bg);
            if (lineTop != 0) { GradientDrawable t = new GradientDrawable(); t.setColor(lineTop); layers.add(t); }
            if (lineBottom != 0) { GradientDrawable b = new GradientDrawable(); b.setColor(lineBottom); layers.add(b); }
            LayerDrawable l = new LayerDrawable(layers.toArray(new Drawable[0]));
            int k = 1;
            if (lineTop != 0) { l.setLayerGravity(k, Gravity.TOP | Gravity.FILL_HORIZONTAL); l.setLayerHeight(k, hair); k++; }
            if (lineBottom != 0) { l.setLayerGravity(k, Gravity.BOTTOM | Gravity.FILL_HORIZONTAL); l.setLayerHeight(k, hair); }
            bg = l;
        }
        v.setBackground(bg);
        if (elevation > 0) {
            v.setElevation(px(elevation));
            if (Build.VERSION.SDK_INT >= 28 && shadow != 0) { v.setOutlineSpotShadowColor(shadow); v.setOutlineAmbientShadowColor(shadow); }
        }
    }

    /** RGBA pixels (R in the low byte, Mojo's Surface order) → an ARGB Bitmap. */
    public Bitmap bitmapOf(int[] rgba, int w, int h) {
        int[] argb = new int[w * h];
        for (int k = 0; k < w * h; k++) {
            int c = rgba[k];
            argb[k] = (c & 0xFF000000) | ((c & 0xFF) << 16) | (c & 0xFF00) | ((c >> 16) & 0xFF);
        }
        return Bitmap.createBitmap(argb, w, h, Bitmap.Config.ARGB_8888);
    }

    /** A button in the theme: its background (fill, corners, ring; a ripple in its ink when pressed), words, padding, least
     *  height, and its icon above (a tool, a tab) or before its words. fill 0: no box, only the ripple. */
    public void styleButton(Button b, int fill, float radius, int ring, float ringW, int ink, String family, int weight, float size,
                            float padV, float padH, float minH, Bitmap icon, float iconDp, boolean iconTop, float elevation, int shadow) {
        b.setAllCaps(false);
        b.setStateListAnimator(null);
        GradientDrawable g = shape(fill, radius, ring, ringW, false);
        GradientDrawable mask = shape(0xFF000000, radius, 0, 0, false);
        b.setBackground(new RippleDrawable(ColorStateList.valueOf((ink & 0x00FFFFFF) | 0x24000000), g, mask));
        b.setTypeface(face(family, weight));
        b.setTextSize(TypedValue.COMPLEX_UNIT_DIP, size);
        b.setTextColor(ink);
        b.setIncludeFontPadding(false);
        b.setMinWidth(0); b.setMinimumWidth(0);
        b.setMinHeight(0); b.setMinimumHeight((int) px(minH));
        b.setPadding((int) px(padH), (int) px(padV), (int) px(padH), (int) px(padV));
        if (icon != null) {
            BitmapDrawable d = new BitmapDrawable(getResources(), icon);
            int side = (int) px(iconDp);
            d.setBounds(0, 0, side, side);
            if (iconTop) b.setCompoundDrawables(null, d, null, null); else b.setCompoundDrawables(d, null, null, null);
            b.setCompoundDrawablePadding((int) px(iconTop ? 3 : 8));
        }
        if (elevation > 0) {
            b.setElevation(px(elevation));
            if (Build.VERSION.SDK_INT >= 28 && shadow != 0) { b.setOutlineSpotShadowColor(shadow); b.setOutlineAmbientShadowColor(shadow); }
        }
    }

    static String oneLine(String s) { return s == null ? "" : s.replace('\r', ' ').replace('\n', ' '); }

    // ---------- goal 92: links out, the clipboard, reminders (mojoui.systemask), a scroll's place kept ----------

    /** sys.open_url(url): ACTION_VIEW (a page in the browser, tel: in the dialer, geo: in a maps app). "" when an app took it, else why not. */
    public String openUrl(String url) {
        try {
            Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            startActivity(i);
            Log.i(TAG, "OPEN_URL: opened " + url);
            return "";
        } catch (ActivityNotFoundException e) {
            Log.i(TAG, "OPEN_URL: no app opens " + url);
            return "nothing on this phone opens it";
        } catch (Exception e) {
            Log.i(TAG, "OPEN_URL: failed " + e);
            return "couldn't open it";
        }
    }

    /** sys.copy(text): the primary clip, read back, so the answer is the system's. "" when it holds the words, else why not. */
    public String copy(String text) {
        ClipboardManager cm = getSystemService(ClipboardManager.class);
        if (cm == null) return "no clipboard";
        cm.setPrimaryClip(ClipData.newPlainText("text", text));
        ClipData back = cm.getPrimaryClip();
        boolean ok = back != null && back.getItemCount() > 0 && back.getItemAt(0).getText() != null && text.contentEquals(back.getItemAt(0).getText());
        Log.i(TAG, "COPY: " + (ok ? "on the clipboard " : "refused ") + text.length() + " chars");
        return ok ? "" : "the clipboard refused it";
    }

    static final String CHANNEL = "mojoui-reminders";
    static final int NOTIFY_REQUEST = 92;
    static final String REMINDERS = "mojoui-reminders";  // (SharedPreferences "r:<id>": each reminder still to come, for "cancel all" and a restart)
    static final String NOTIFY_OFF = "notifications are off for this app";
    static final String NOTIFY_WAIT = "waiting for permission";
    static final String KEPT_SEP = String.valueOf((char) 0x1F);  // (a kept reminder's fields: the unit separator, which no title or body carries)
    private boolean askedNotify;  // (asked once a launch: after two refusals Android itself answers at once, with no dialog)
    private boolean notifyWaiting;  // (the dialog is up)
    private final java.util.ArrayList<Integer> notifyHeld = new java.util.ArrayList<>();  // (answers held until the person decides)

    static boolean shows(Context c) {
        boolean granted = Build.VERSION.SDK_INT < 33 || c.checkSelfPermission("android.permission.POST_NOTIFICATIONS") == PackageManager.PERMISSION_GRANTED;
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        return granted && (nm == null || nm.areNotificationsEnabled());
    }

    static void channel(Context c) {
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        if (nm != null) nm.createNotificationChannel(new NotificationChannel(CHANNEL, "Reminders", NotificationManager.IMPORTANCE_HIGH));
    }

    static PendingIntent reminder(Context c, String id, String title, String body, int flags) {
        Intent i = new Intent(c, Reminder.class).putExtra("id", id).putExtra("title", title).putExtra("body", body);
        i.setAction("dev.mojoui.REMINDER." + id);  // (one PendingIntent per id: the same id replaces its alarm)
        return PendingIntent.getBroadcast(c, id.hashCode(), i, flags | PendingIntent.FLAG_IMMUTABLE);
    }

    /** The alarm (exact when the system grants exact alarms, else a near one); true when exact. */
    static boolean alarm(Context c, String id, String title, String body, long at) {
        AlarmManager am = c.getSystemService(AlarmManager.class);
        if (am == null) return false;
        boolean exact = Build.VERSION.SDK_INT < 31 || am.canScheduleExactAlarms();
        PendingIntent pi = reminder(c, id, title, body, PendingIntent.FLAG_UPDATE_CURRENT);
        if (exact) am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi); else am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi);
        return exact;
    }

    /** sys.schedule_notify: an alarm that posts a notification on the reminders channel, the app open or not, kept in
     *  SharedPreferences so a restart puts it back (AlarmManager forgets its alarms when the phone restarts; Boot re-sets them).
     *  The permission is asked once a launch on Android 13+ (the alarm is set either way). "" when it will show, NOTIFY_WAIT
     *  while the dialog is up (`msg` is answered when the person decides: "scheduled" or NOTIFY_OFF), or why not. */
    public String notifyAt(String id, String title, String body, long delayMs, int msg) {
        channel(this);
        boolean granted = Build.VERSION.SDK_INT < 33 || checkSelfPermission("android.permission.POST_NOTIFICATIONS") == PackageManager.PERMISSION_GRANTED;
        if (!granted && !askedNotify) {
            askedNotify = true;
            notifyWaiting = true;
            requestPermissions(new String[] { "android.permission.POST_NOTIFICATIONS" }, NOTIFY_REQUEST);
        }
        if (getSystemService(AlarmManager.class) == null) return "no alarm service";
        long wait = Math.max(delayMs, 1000);
        long at = System.currentTimeMillis() + wait;
        boolean exact = alarm(this, id, title, body, at);
        getSharedPreferences(REMINDERS, MODE_PRIVATE).edit().putString("r:" + id, at + KEPT_SEP + title + KEPT_SEP + body).apply();
        Log.i(TAG, "NOTIFY: scheduled " + id + " in " + (wait / 1000) + "s exact=" + exact + " permission=" + granted);
        if (!granted && notifyWaiting) {
            if (msg != 0) notifyHeld.add(msg);
            return NOTIFY_WAIT;
        }
        return shows(this) ? "" : NOTIFY_OFF;
    }

    /** sys.cancel_notify(id): its alarm (a notification already posted stays, as on iOS); "" cancels every reminder still to come. */
    public void unnotify(String id) {
        SharedPreferences p = getSharedPreferences(REMINDERS, MODE_PRIVATE);
        java.util.List<String> gone = new java.util.ArrayList<>();
        if (id.isEmpty()) {
            for (String k : p.getAll().keySet()) if (k.startsWith("r:")) gone.add(k.substring(2));
        } else {
            gone.add(id);
        }
        AlarmManager am = getSystemService(AlarmManager.class);
        SharedPreferences.Editor e = p.edit();
        for (String g : gone) {
            PendingIntent pi = reminder(this, g, "", "", PendingIntent.FLAG_NO_CREATE);
            if (pi != null && am != null) { am.cancel(pi); pi.cancel(); }
            e.remove("r:" + g);
        }
        e.apply();
        Log.i(TAG, "NOTIFY: cancelled " + (id.isEmpty() ? "all (" + gone.size() + ")" : id));
    }

    /** After a restart (or an update of the app): the reminders still to come put back. One whose time passed while the phone
     *  was off is posted now if it is under two hours late (late news of a check-in or an airport time is still news), else
     *  dropped. */
    public static final class Boot extends BroadcastReceiver {
        @Override public void onReceive(Context c, Intent i) {
            String a = String.valueOf(i.getAction());
            if (!a.equals(Intent.ACTION_BOOT_COMPLETED) && !a.equals(Intent.ACTION_MY_PACKAGE_REPLACED)) return;
            SharedPreferences p = c.getSharedPreferences(REMINDERS, MODE_PRIVATE);
            SharedPreferences.Editor e = p.edit();
            long now = System.currentTimeMillis();
            int back = 0, late = 0, dropped = 0;
            for (java.util.Map.Entry<String, ?> kv : p.getAll().entrySet()) {
                if (!kv.getKey().startsWith("r:") || !(kv.getValue() instanceof String)) continue;
                String[] f = ((String) kv.getValue()).split(KEPT_SEP, 3);
                long at = 0;
                try { at = Long.parseLong(f[0]); } catch (NumberFormatException x) { at = 0; }
                if (f.length < 3 || at < now - 2 * 3600_000L) {
                    e.remove(kv.getKey());
                    dropped++;
                    continue;
                }
                if (at <= now) late++; else back++;
                alarm(c, kv.getKey().substring(2), f[1], f[2], Math.max(at, now + 1000));
            }
            e.apply();
            Log.i(TAG, "NOTIFY: restored " + back + " late=" + late + " dropped=" + dropped + " after " + (a.equals(Intent.ACTION_BOOT_COMPLETED) ? "a restart" : "an update"));
        }
    }

    /** A reminder's alarm: its notification on the reminders channel; a tap opens the app. */
    public static final class Reminder extends BroadcastReceiver {
        @Override public void onReceive(Context c, Intent i) {
            channel(c);
            String id = String.valueOf(i.getStringExtra("id"));
            c.getSharedPreferences(REMINDERS, MODE_PRIVATE).edit().remove("r:" + id).apply();  // (posted: nothing for a restart to put back)
            String body = String.valueOf(i.getStringExtra("body"));
            Intent open = c.getPackageManager().getLaunchIntentForPackage(c.getPackageName());
            PendingIntent tap = open == null ? null : PendingIntent.getActivity(c, 0, open, PendingIntent.FLAG_IMMUTABLE);
            Notification n = new Notification.Builder(c, CHANNEL).setSmallIcon(android.R.drawable.ic_popup_reminder)
                    .setContentTitle(i.getStringExtra("title")).setContentText(body).setStyle(new Notification.BigTextStyle().bigText(body))
                    .setAutoCancel(true).setContentIntent(tap).build();
            NotificationManager nm = c.getSystemService(NotificationManager.class);
            boolean allowed = Build.VERSION.SDK_INT < 33 || c.checkSelfPermission("android.permission.POST_NOTIFICATIONS") == PackageManager.PERMISSION_GRANTED;
            if (nm != null) nm.notify(id, NOTIFY_REQUEST, n);
            Log.i(TAG, "NOTIFY: posted " + id + " permission=" + allowed);
        }
    }

    /** Scroll(keep=…): a rebuilt ScrollView put back where the old one was, once it has its size and before it is drawn. */
    public void keepScroll(final ScrollView v, final int y) {
        v.getViewTreeObserver().addOnPreDrawListener(new ViewTreeObserver.OnPreDrawListener() {
            public boolean onPreDraw() {
                v.getViewTreeObserver().removeOnPreDrawListener(this);
                v.scrollTo(0, y);
                Log.i(TAG, "SCROLL: kept y=" + v.getScrollY() + " asked=" + y);
                return true;
            }
        });
    }

    /** Every stack (VStack, HStack, Grid, NavBar), sized as the other hosts size one. When its own cross size is wrap-content
     *  (a VStack's width, an HStack's height), LinearLayout takes that size from its wrap children only: a filling child
     *  (MATCH_PARENT across) counts for nothing. So a Markdown block (filled paragraphs and empty gaps) came out 0 px wide
     *  and its words never drew (goal 106 C3). The web (a 100% width in a shrink-to-fit box) and AppKit count a filling
     *  child at its natural size, then stretch it to the stack: so does this, with one more measure only for such stacks. */
    public static final class Stack extends LinearLayout {
        public Stack(Context c) { super(c); }

        /** `adb shell setprop log.tag.MojoStack VERBOSE` before the app starts: every Stack measure is logged (M = measured,
         *  H = the same specs as its last measure, answered from it), so a probe can count passes (review C6). */
        private static final boolean TRACE = Log.isLoggable("MojoStack", Log.VERBOSE);

        private int kept = Gravity.START | Gravity.TOP;  // (LinearLayout's own default; its getter is API 24+, kept here)
        private boolean wrapped;  // the last measure put this row's children on more than one line (onLayout places them)
        private int[] lineOf = new int[0], lineH = new int[0], lineGap = new int[0];
        private int lines;
        // Own widths (max-content) of the children and of the stack, kept until a layout request below it (text, size,
        // children changed): a child's own width doesn't depend on the room it's given, so one walk a layout serves all
        private int[] natOf = new int[0];
        private boolean natOk, natSelfOk;
        private int natSelf;
        // The last measure's specs and result: measured again with the same specs (nothing below asked for a layout since),
        // the children still hold that measure, so it is answered without measuring them again (Android's own cache is off
        // during a layout pass: PFLAG_FORCE_LAYOUT)
        private boolean lastOk;
        private int lastW, lastH, lastMW, lastMH;

        @Override public void setGravity(int g) { super.setGravity(g); kept = g; lastOk = false; }
        @Override public void setOrientation(int o) { super.setOrientation(o); natOk = natSelfOk = lastOk = false; }
        @Override public void requestLayout() { natOk = natSelfOk = lastOk = false; super.requestLayout(); }
        // (a forced layout, a configuration change, a layout direction or an edited LayoutParams, measures again for real)
        @Override public void forceLayout() { natOk = natSelfOk = lastOk = false; super.forceLayout(); }
        @Override public void onViewAdded(View c) { super.onViewAdded(c); natOk = natSelfOk = lastOk = false; }
        @Override public void onViewRemoved(View c) { super.onViewRemoved(c); natOk = natSelfOk = lastOk = false; }

        @Override protected void onMeasure(int wSpec, int hSpec) {
            if (lastOk && wSpec == lastW && (hSpec == lastH || (wrapped && MeasureSpec.getMode(hSpec) == MeasureSpec.EXACTLY
                    && MeasureSpec.getSize(hSpec) == (lastMH & MEASURED_SIZE_MASK)))) {
                // (the same specs; or a wrapped row now told exactly the height its lines took, as a filling child is:
                // its children measure the same, so a stretched nested row costs no second measure of its subtree)
                if (TRACE) Log.v("MojoStack", "H");
                setMeasuredDimension(lastMW, lastMH);
                return;
            }
            if (TRACE) Log.v("MojoStack", "M");
            measureNow(wSpec, hSpec);
            lastW = wSpec; lastH = hSpec; lastMW = getMeasuredWidthAndState(); lastMH = getMeasuredHeightAndState(); lastOk = true;
        }

        private void measureNow(int wSpec, int hSpec) {
            wrapped = false;
            boolean vertical = getOrientation() == VERTICAL;
            // A row whose children, at their own widths, don't fit the room it was given wraps onto more lines, as the web's
            // flex row does (flex-wrap): LinearLayout never shrinks or wraps, so the last children went past the screen's edge
            if (!vertical && MeasureSpec.getMode(wSpec) != MeasureSpec.UNSPECIFIED && overflows(wSpec)) { wrap(wSpec, hSpec); return; }
            int cross = vertical ? wSpec : hSpec;
            boolean exactCross = MeasureSpec.getMode(cross) == MeasureSpec.EXACTLY;
            // Pass 1: the stack sized from every child's natural size. A filling child is measured as wrap-content for it;
            // a plain View (a Divider: no content of its own) as 0, since View.getDefaultSize answers AT_MOST with all the
            // room offered and a one-line row stood the screen's height (review C4). LayoutParams' fields are set directly
            // (no setLayoutParams: no new layout request) and put back in `finally`, so a throw can't leave them changed.
            int n = getChildCount();
            int[] was = null;
            try {
                for (int i = 0; i < n && !exactCross; i++) {
                    View c = getChildAt(i);
                    if (c.getVisibility() == GONE) continue;
                    LinearLayout.LayoutParams lp = (LinearLayout.LayoutParams) c.getLayoutParams();
                    if ((vertical ? lp.width : lp.height) != LayoutParams.MATCH_PARENT) continue;
                    if (was == null) was = new int[n];
                    was[i] = 1;
                    int stand = c.getClass() == View.class ? 0 : LayoutParams.WRAP_CONTENT;
                    if (vertical) lp.width = stand; else lp.height = stand;
                }
                super.onMeasure(wSpec, hSpec);
            } finally {
                for (int i = 0; was != null && i < n; i++) {
                    if (was[i] == 0) continue;
                    LinearLayout.LayoutParams lp = (LinearLayout.LayoutParams) getChildAt(i).getLayoutParams();
                    if (vertical) lp.width = LayoutParams.MATCH_PARENT; else lp.height = LayoutParams.MATCH_PARENT;
                }
            }
            if (was == null) return;  // (no filling child: one pass, as a plain LinearLayout)
            // Pass 2: at that size exactly, so the fills stretch to it (the only extra pass, and only for such stacks)
            int exact = MeasureSpec.makeMeasureSpec(vertical ? getMeasuredWidth() : getMeasuredHeight(), MeasureSpec.EXACTLY);
            if (vertical) super.onMeasure(exact, hSpec); else super.onMeasure(wSpec, exact);
        }

        // ---- own widths (max-content, the web's flex base size for an auto basis) ----

        /** This stack's own width: its children's own widths side by side (a row) or the widest (a column), plus padding. */
        int natural() {
            if (natSelfOk) return natSelf;
            naturals();
            boolean vertical = getOrientation() == VERTICAL;
            int w = 0;
            for (int i = 0; i < getChildCount(); i++) {
                View c = getChildAt(i);
                if (c.getVisibility() == GONE) continue;
                LinearLayout.LayoutParams lp = (LinearLayout.LayoutParams) c.getLayoutParams();
                int outer = (vertical ? natOf[i] : basis(i, lp)) + lp.leftMargin + lp.rightMargin;
                w = vertical ? Math.max(w, outer) : w + outer;
            }
            natSelf = Math.max(w + getPaddingLeft() + getPaddingRight(), getSuggestedMinimumWidth());
            natSelfOk = true;
            return natSelf;
        }

        private void naturals() {
            if (natOk && natOf.length == getChildCount()) return;
            int n = getChildCount(), before = touched;
            if (natOf.length != n) natOf = new int[n];
            for (int i = 0; i < n; i++) {
                View c = getChildAt(i);
                natOf[i] = c.getVisibility() == GONE ? 0 : ownWidth(c);
            }
            natOk = true;
            if (touched != before) { lastOk = false; super.forceLayout(); }  // (a child was measured for this: measure them all again; the widths just found stay)
        }

        /** Views measured (with no width limit) for their own widths since the process started: whoever's walk measured one
         *  forces its own next measure, so no view keeps that measure (Android's caches would answer from it). */
        private static int touched;

        /** A view's own width: the width the app set; a stack's from its children (the stack itself is never measured for
         *  this); a plain LinearLayout or FrameLayout (a ScrollView, a control's box) from its children the same way; any
         *  other view measured once with no width limit (a text on one line), then forced to measure again for real. */
        static int ownWidth(View c) {
            ViewGroup.LayoutParams lp = c.getLayoutParams();
            if (lp != null && lp.width >= 0) return lp.width;
            if (c instanceof Stack) return ((Stack) c).natural();
            if (c instanceof LinearLayout || c instanceof FrameLayout) {
                ViewGroup g = (ViewGroup) c;
                boolean row = g instanceof LinearLayout && ((LinearLayout) g).getOrientation() == HORIZONTAL;
                int w = 0, before = touched;
                for (int i = 0; i < g.getChildCount(); i++) {
                    View k = g.getChildAt(i);
                    if (k.getVisibility() == GONE) continue;
                    int outer = ownWidth(k);
                    if (k.getLayoutParams() instanceof ViewGroup.MarginLayoutParams) {
                        ViewGroup.MarginLayoutParams m = (ViewGroup.MarginLayoutParams) k.getLayoutParams();
                        outer += m.leftMargin + m.rightMargin;
                    }
                    w = row ? w + outer : Math.max(w, outer);
                }
                if (touched != before) g.forceLayout();
                return Math.max(w + g.getPaddingLeft() + g.getPaddingRight(), g.getMinimumWidth());
            }
            int u = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED);
            c.measure(u, u);
            c.forceLayout();
            touched++;
            return c.getMeasuredWidth();
        }

        /** A child's length along this row for overflow and lines: a growing child (a weight: Spacer, .grow()) counts from
         *  0 or its set width, as the web's `flex: 1 1 0`, so it never wraps a row by itself; any other, its own width. */
        private int basis(int i, LinearLayout.LayoutParams lp) {
            return lp.weight > 0 ? Math.max(lp.width, 0) : natOf[i];
        }

        /** Whether the children, at their own widths and margins, are wider than the room the row was given. No measure. */
        private boolean overflows(int wSpec) {
            naturals();
            int total = getPaddingLeft() + getPaddingRight();
            for (int i = 0; i < getChildCount(); i++) {
                View c = getChildAt(i);
                if (c.getVisibility() == GONE) continue;
                LinearLayout.LayoutParams lp = (LinearLayout.LayoutParams) c.getLayoutParams();
                total += lp.leftMargin + lp.rightMargin + basis(i, lp);
            }
            return total > MeasureSpec.getSize(wSpec);
        }

        private static boolean fills(View c, LinearLayout.LayoutParams lp) {
            return lp.height == LayoutParams.MATCH_PARENT;
        }

        /** The wrapped row (the web's flex-wrap: wrap, line by line): lines from the children's own widths (a child starts
         *  a new line when it doesn't fit beside the ones before it; its leading gap, the stack's spacing, becomes the gap
         *  above that line); a wrap-content child at most its own width and at most its line's room (a long text wraps
         *  inside it); a child the app sized keeps its size; growing children share their line's free room. Each child is
         *  measured once at its own height; the line is as tall as its tallest child (a filling one included, as the web's
         *  stretched items); then only the filling children of another height are measured again, stretched to it (a
         *  Divider beside taller cards stands their height; alone on a line it stays 0). */
        private void wrap(int wSpec, int hSpec) {
            int n = getChildCount();
            int pl = getPaddingLeft(), pr = getPaddingRight(), pt = getPaddingTop(), pb = getPaddingBottom();
            int avail = Math.max(0, MeasureSpec.getSize(wSpec) - pl - pr);
            if (lineOf.length < n) { lineOf = new int[n]; lineH = new int[n]; lineGap = new int[n]; }
            lines = 0;
            int x = 0;
            for (int i = 0; i < n; i++) {  // 1. lines
                View c = getChildAt(i);
                lineOf[i] = -1;
                if (c.getVisibility() == GONE) continue;
                LinearLayout.LayoutParams lp = (LinearLayout.LayoutParams) c.getLayoutParams();
                int b = basis(i, lp);
                if (lines == 0) { lines = 1; lineGap[0] = 0; x = lp.leftMargin + b + lp.rightMargin; }
                else if (x + lp.leftMargin + b + lp.rightMargin > avail) { lineGap[lines++] = lp.leftMargin; x = b + lp.rightMargin; }
                else x += lp.leftMargin + b + lp.rightMargin;
                lineOf[i] = lines - 1;
            }
            int contentH = pt + pb;
            for (int line = 0; line < lines; line++) {  // 2. each line: widths, then the non-fills, then the fills
                int width = 0;
                float weights = 0;
                boolean first = true;
                for (int i = 0; i < n; i++) {
                    if (lineOf[i] != line) continue;
                    LinearLayout.LayoutParams lp = (LinearLayout.LayoutParams) getChildAt(i).getLayoutParams();
                    width += (first && line > 0 ? 0 : lp.leftMargin) + basis(i, lp) + lp.rightMargin;
                    first = false;
                    weights += lp.weight;
                }
                int free = Math.max(0, avail - width), lh = 0;
                for (int pass = 0; pass < 2; pass++) {  // (pass 0: every child at its own height; pass 1: the fills that differ stretched)
                    first = true;
                    for (int i = 0; i < n; i++) {
                        if (lineOf[i] != line) continue;
                        View c = getChildAt(i);
                        LinearLayout.LayoutParams lp = (LinearLayout.LayoutParams) c.getLayoutParams();
                        int lead = first && line > 0 ? 0 : lp.leftMargin;  // (a line's first child has no gap before it)
                        first = false;
                        boolean fill = fills(c, lp);
                        int ws;
                        if (lp.weight > 0) ws = MeasureSpec.makeMeasureSpec(Math.max(lp.width, 0) + (int) (free * lp.weight / weights), MeasureSpec.EXACTLY);
                        else if (lp.width >= 0) ws = MeasureSpec.makeMeasureSpec(lp.width, MeasureSpec.EXACTLY);
                        else ws = MeasureSpec.makeMeasureSpec(Math.max(0, Math.min(natOf[i], avail - lead - lp.rightMargin)), MeasureSpec.AT_MOST);
                        if (pass == 1) {
                            if (fill && c.getMeasuredHeight() + lp.topMargin + lp.bottomMargin != lh)
                                c.measure(ws, MeasureSpec.makeMeasureSpec(Math.max(0, lh - lp.topMargin - lp.bottomMargin), MeasureSpec.EXACTLY));
                            continue;
                        }
                        int hs;
                        if (!fill) hs = getChildMeasureSpec(hSpec, pt + pb + lp.topMargin + lp.bottomMargin, lp.height);
                        else hs = c.getClass() == View.class ? MeasureSpec.makeMeasureSpec(0, MeasureSpec.EXACTLY)  // (a Divider: none of its own)
                                : getChildMeasureSpec(hSpec, pt + pb + lp.topMargin + lp.bottomMargin, LayoutParams.WRAP_CONTENT);
                        c.measure(ws, hs);
                        lh = Math.max(lh, c.getMeasuredHeight() + lp.topMargin + lp.bottomMargin);
                    }
                }
                lineH[line] = lh;
                contentH += lineH[line] + lineGap[line];
            }
            // As wide as it was given (its children overflowed it), as tall as its lines
            setMeasuredDimension(MeasureSpec.getSize(wSpec), resolveSizeAndState(Math.max(contentH, getSuggestedMinimumHeight()), hSpec, 0));
            wrapped = true;
        }

        @Override protected void onLayout(boolean changed, int l, int t, int r, int b) {
            if (!wrapped) { super.onLayout(changed, l, t, r, b); return; }
            int n = getChildCount();
            int pl = getPaddingLeft(), pr = getPaddingRight(), pt = getPaddingTop(), pb = getPaddingBottom();
            int along = Gravity.getAbsoluteGravity(kept, getLayoutDirection()) & Gravity.HORIZONTAL_GRAVITY_MASK;
            int across = kept & Gravity.VERTICAL_GRAVITY_MASK;
            int avail = r - l - pl - pr, contentH = 0;
            for (int line = 0; line < lines; line++) contentH += lineH[line] + lineGap[line];
            int room = Math.max(0, b - t - pt - pb - contentH);  // (lines taller than the row run off its bottom, as the web's do; the first stay seen)
            int y = pt + (across == Gravity.CENTER_VERTICAL ? room / 2 : across == Gravity.BOTTOM ? room : 0);
            for (int line = 0; line < lines; line++) {  // (each line placed by the stack's gravity, as LinearLayout places its one line)
                y += lineGap[line];
                int width = 0;
                boolean first = true;
                for (int i = 0; i < n; i++) {
                    if (lineOf[i] != line) continue;
                    LinearLayout.LayoutParams lp = (LinearLayout.LayoutParams) getChildAt(i).getLayoutParams();
                    width += (first && line > 0 ? 0 : lp.leftMargin) + getChildAt(i).getMeasuredWidth() + lp.rightMargin;
                    first = false;
                }
                int spareW = Math.max(0, avail - width);  // (a line wider than the row starts at its leading edge, as on the web)
                int x = pl + (along == Gravity.CENTER_HORIZONTAL ? spareW / 2 : along == Gravity.RIGHT ? spareW : 0);
                first = true;
                for (int i = 0; i < n; i++) {
                    if (lineOf[i] != line) continue;
                    View c = getChildAt(i);
                    LinearLayout.LayoutParams lp = (LinearLayout.LayoutParams) c.getLayoutParams();
                    x += first && line > 0 ? 0 : lp.leftMargin;
                    first = false;
                    int w = c.getMeasuredWidth(), h = c.getMeasuredHeight();
                    int g = lp.gravity >= 0 ? lp.gravity & Gravity.VERTICAL_GRAVITY_MASK : across;
                    int spare = lineH[line] - h - lp.topMargin - lp.bottomMargin;
                    int top = y + lp.topMargin + (g == Gravity.CENTER_VERTICAL ? spare / 2 : g == Gravity.BOTTOM ? spare : 0);
                    c.layout(x, top, x + w, top + h);
                    x += w + lp.rightMargin;
                }
                y += lineH[line];
            }
        }
    }
}
