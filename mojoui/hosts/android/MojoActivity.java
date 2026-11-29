// The one Java file in mojo-ui. It belongs to the framework, never to an app: Android only
// calls Java objects back (listeners, adapters, frame callbacks), so this Activity forwards
// every callback to Mojo (libmojoui.so, mojoui/hosts/android.mojo), which builds the views.
package dev.mojoui;

import android.Manifest;
import android.app.Activity;
import android.content.pm.PackageManager;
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
    public boolean onTouch(View v, MotionEvent e) {  // a canvas owns its gestures (no scrolling parent steals them)
        if (e.getActionMasked() == MotionEvent.ACTION_DOWN) v.getParent().requestDisallowInterceptTouchEvent(true);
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

    static String oneLine(String s) { return s == null ? "" : s.replace('\r', ' ').replace('\n', ' '); }
}
