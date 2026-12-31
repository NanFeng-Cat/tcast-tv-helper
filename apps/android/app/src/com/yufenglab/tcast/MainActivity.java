package com.yufenglab.tcast;

import android.app.Activity;
import android.animation.ValueAnimator;
import android.annotation.SuppressLint;
import android.app.AlertDialog;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Camera;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.LinearGradient;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RadialGradient;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.net.wifi.WifiManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.view.DisplayCutout;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewOutlineProvider;
import android.view.WindowInsets;
import android.view.animation.AccelerateDecelerateInterpolator;
import android.view.animation.DecelerateInterpolator;
import android.view.inputmethod.InputMethodManager;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.InetAddress;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public class MainActivity extends Activity {
    private static final int REQ_PICK_APK = 4001;

    // Gate page kinds
    private static final int GK_CHECKING = 0;
    private static final int GK_ALLOWED = 1;
    private static final int GK_NEED_OPEN = 2;
    private static final int GK_SLAB = 3;
    private static final int GK_SPOOF = 4;

    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private ExecutorService worker = Executors.newSingleThreadExecutor();
    private TCastProtocol client = new TCastProtocol();
    private volatile boolean connected = false;
    private volatile boolean connecting = false;
    private String currentHost = "";

    private FoldMonitor foldMonitor;
    private volatile boolean spoofChecked = false;
    private volatile boolean isSpoof = false;
    private String spoofReason = "";
    private int lastFoldState = FoldMonitor.NO_HINGE;
    private String lastFoldDetail = "";
    private boolean lastHingeEvidence = false;

    private DeviceGate.FormGuess lastGuess = null;
    private volatile String webForm = null;
    private volatile String webSource = null;

    private int gateKind = GK_CHECKING;
    private String formCode = "slab";
    private String formSource = "sys";
    private boolean isTriFold = false;
    private String modelSummary = "";
    private int lastBuiltGateKind = -1;
    private int lastBuiltGateLangRev = -1;
    private boolean lastBuiltGateTri = false;
    private boolean mainBuilt = false;
    private int mainLayoutBucket = -1; // 3, 2, 1
    private int narrowTab = 0; // 0 remote, 1 apps, 2 conn
    private boolean destroyed = false;
    private int langRev = 0;

    // root containers
    private FrameLayout rootFrame, contentWrap, pageMain, pageGate, langMenuOverlay, splashOverlay;
    private AuroraBackground auroraBg;
    private View pageMainRoot, pageGateRoot;

    // themed tracking
    private final List<TextView> bodyLabels = new ArrayList<TextView>();
    private final List<TextView> subLabels = new ArrayList<TextView>();
    private final List<TextView> dimLabels = new ArrayList<TextView>();
    private final List<View> redrawViews = new ArrayList<View>();

    // main widgets
    private TextView statusPill, shapePill, installStatusText, logText;
    private GlassKit.GlassButton btnConnect, btnMode, btnTheme;
    private GlassKit.GlassInput ipInput, portInput, pkgInput, urlInput, macInput;
    private GlassKit.AppListView appList;
    private GlassKit.ProgressLine installBar;
    private ScrollView logScroll;


    // persisted form fields across responsive layout rebuilds
    private String savedIp = "", savedPort = "6553", savedMac = "", savedPkg = "", savedUrl = "";
    private final List<String> savedApps = new ArrayList<String>();
    private String savedSelectedPkg = "";

    private final String[] modes = {"auto", "plaintext", "encrypted"};
    private final String[] modeLabels = new String[3];
    private int modeIdx = 0;

    private volatile boolean installCancel = false;
    private LocalApkServer activeServer;

    // animation handles
    private ValueAnimator unfoldAnimator;
    private float unfoldPhase = 0f;
    private UnfoldAnimView activeUnfoldView;
    private ValueAnimator splashAnimator;
    private boolean splashVisible = false;

    // splash child handles
    private View spLogo, spRing;
    private TextView spTitle, spSub;
    private View spBarFill;

    private final Runnable keepAliveTask = new Runnable() {
        @Override
        public void run() {
            if (destroyed) return;
            if (connected && client.isConnected() && pageMain != null && pageMain.getVisibility() == View.VISIBLE) {
                worker.execute(() -> {
                    try { client.heartbeat(); client.readAvailable(0.15, null); } catch (Exception ignored) { }
                });
            }
            mainHandler.postDelayed(this, 10000);
        }
    };

    private final Runnable gateTickRunnable = new Runnable() {
        @Override
        public void run() {
            if (destroyed) return;
            evaluateGate();
            mainHandler.postDelayed(this, 1500);
        }
    };

    private static class AuroraBackground extends View {
        public AuroraBackground(Context ctx) {
            super(ctx);
            setWillNotDraw(false);
        }
        @Override
        protected void onSizeChanged(int w, int h, int oldw, int oldh) {
            super.onSizeChanged(w, h, oldw, oldh);
            regenerate(w, h);
        }
        void regenerate(int w, int h) {
            if (w > 0 && h > 0) {
                GlassKit.bgBitmap = GlassKit.buildAurora(getContext(), w, h);
                int[] loc = new int[2];
                getLocationInWindow(loc);
                GlassKit.bgWindowX = loc[0];
                GlassKit.bgWindowY = loc[1];
            }
        }
        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            if (GlassKit.bgBitmap != null && !GlassKit.bgBitmap.isRecycled()) {
                canvas.drawBitmap(GlassKit.bgBitmap, 0, 0, new Paint(Paint.ANTI_ALIAS_FLAG));
            } else {
                canvas.drawColor(GlassKit.dark ? Color.rgb(10, 16, 32) : Color.rgb(236, 243, 253));
            }
        }
    }

    private static class MaxHeightScrollView extends ScrollView {
        private final int maxH;
        MaxHeightScrollView(Context ctx, int maxHeightPx) {
            super(ctx);
            this.maxH = maxHeightPx;
            setVerticalScrollBarEnabled(false);
        }
        @Override
        protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
            super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(maxH, MeasureSpec.AT_MOST));
        }
    }

    /** Centers child card with max width 520dp; parent wrapped in ScrollView so short screens never clip. */
    private static class GateCenterBox extends FrameLayout {
        private final float maxCardW;
        GateCenterBox(Context ctx) {
            super(ctx);
            maxCardW = GlassKit.dp(ctx, 520);
        }
        @Override
        protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
            int w = MeasureSpec.getSize(widthMeasureSpec);
            if (w <= 0) w = getResources().getDisplayMetrics().widthPixels;
            int childW = Math.min(w - GlassKit.dp(getContext(), 32), (int) maxCardW);
            if (childW < GlassKit.dp(getContext(), 200)) childW = w - GlassKit.dp(getContext(), 24);
            int childWSpec = MeasureSpec.makeMeasureSpec(Math.max(1, childW), MeasureSpec.EXACTLY);
            int childHSpec = MeasureSpec.makeMeasureSpec(MeasureSpec.getSize(heightMeasureSpec), MeasureSpec.AT_MOST);
            if (getChildCount() > 0) {
                getChildAt(0).measure(childWSpec, childHSpec);
                int chH = getChildAt(0).getMeasuredHeight();
                int h = MeasureSpec.getSize(heightMeasureSpec);
                if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.AT_MOST || h <= 0) h = Math.max(chH, getSuggestedMinimumHeight());
                setMeasuredDimension(w, h);
            } else {
                super.onMeasure(widthMeasureSpec, heightMeasureSpec);
            }
        }
        @Override
        protected void onLayout(boolean changed, int l, int t, int r, int b) {
            if (getChildCount() == 0) return;
            View c = getChildAt(0);
            int cw = c.getMeasuredWidth(), ch = c.getMeasuredHeight();
            int left = (r - l - cw) / 2;
            int top = Math.max(GlassKit.dp(getContext(), 48), (b - t - ch) / 2);
            c.layout(left, top, left + cw, top + ch);
        }
    }

    /** 3D perspective unfold animation using android.graphics.Camera; supports dual-fold and tri-fold (3 panels). */
    private static class UnfoldAnimView extends View {
        float phase = 0f; // 0..1 loop
        boolean triFold = false;
        UnfoldAnimView(Context ctx) {
            super(ctx);
            setWillNotDraw(false);
        }
        private float angleFromPhase(float t) {
            // 0..0.32 unfold 78->0; 0.32..0.62 hold 0; 0.62..0.94 fold 0->78; 0.94..1 hold 78
            float deg = 78f;
            if (t < 0.32f) {
                float k = t / 0.32f;
                k = (float) (0.5 - 0.5 * Math.cos(Math.PI * k));
                deg = 78f * (1f - k);
            } else if (t < 0.62f) {
                deg = 0f;
            } else if (t < 0.94f) {
                float k = (t - 0.62f) / 0.32f;
                k = (float) (0.5 - 0.5 * Math.cos(Math.PI * k));
                deg = 78f * k;
            }
            return deg;
        }

        private void drawPanel(Canvas canvas, float left, float top, float w, float h, float pivotX, float angleY, boolean alt) {
            Matrix m = new Matrix();
            Camera cam = new Camera();
            cam.save();
            cam.rotateY(angleY);
            cam.getMatrix(m);
            cam.restore();
            m.preTranslate(-pivotX, -(top + h / 2f));
            m.postTranslate(pivotX, top + h / 2f);

            canvas.save();
            canvas.concat(m);
            RectF r = new RectF(left, top, left + w, top + h);
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
            float rad = GlassKit.dp(getContext(), 11);
            p.setShader(new LinearGradient(left, top, left + w, top + h,
                    alt ? Color.rgb(88, 72, 245) : Color.rgb(44, 162, 255),
                    alt ? Color.rgb(30, 120, 255) : Color.rgb(96, 68, 240), Shader.TileMode.CLAMP));
            canvas.drawRoundRect(r, rad, rad, p);
            p.setShader(null);
            p.setStyle(Paint.Style.STROKE);
            p.setStrokeWidth(2f);
            p.setColor(Color.argb(170, 255, 255, 255));
            canvas.drawRoundRect(r, rad, rad, p);

            // screen inner bars
            p.setStyle(Paint.Style.FILL);
            p.setColor(Color.argb(110, 255, 255, 255));
            canvas.drawRoundRect(new RectF(left + 10, top + h - 28, left + w - 12, top + h - 23), 2, 2, p);
            p.setColor(Color.argb(60, 255, 255, 255));
            canvas.drawRoundRect(new RectF(left + 10, top + h - 19, left + w - 24, top + h - 15), 2, 2, p);
            canvas.restore();
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            float cx = getWidth() / 2f, cy = getHeight() / 2f;
            float angle = angleFromPhase(phase);

            Paint halo = new Paint(Paint.ANTI_ALIAS_FLAG);
            halo.setShader(new RadialGradient(cx, cy, Math.min(getWidth(), getHeight()) * 0.48f,
                    Color.argb(90, 43, 140, 255), Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawCircle(cx, cy, Math.min(getWidth(), getHeight()) * 0.48f, halo);

            if (triFold) {
                float pw = GlassKit.dp(getContext(), 68), ph = GlassKit.dp(getContext(), 108), gap = GlassKit.dp(getContext(), 3);
                float totalW = pw * 3 + gap * 2;
                float x0 = cx - totalW / 2f;
                drawPanel(canvas, x0, cy - ph / 2f, pw, ph, x0 + pw, -angle, false);
                drawPanel(canvas, x0 + pw + gap, cy - ph / 2f, pw, ph, x0 + pw + gap, 0f, true);
                drawPanel(canvas, x0 + 2 * (pw + gap), cy - ph / 2f, pw, ph, x0 + 2 * (pw + gap), angle, false);
            } else {
                float pw = GlassKit.dp(getContext(), 86), ph = GlassKit.dp(getContext(), 114), gap = GlassKit.dp(getContext(), 3);
                float totalW = pw * 2 + gap;
                float x0 = cx - totalW / 2f;
                drawPanel(canvas, x0, cy - ph / 2f, pw, ph, x0 + pw, -angle, false);
                drawPanel(canvas, x0 + pw + gap, cy - ph / 2f, pw, ph, x0 + pw + gap, angle, true);
            }
        }
    }

    private static class SlabArtView extends View {
        SlabArtView(Context ctx) { super(ctx); setWillNotDraw(false); }
        @Override
        protected void onDraw(Canvas canvas) {
            float cx = getWidth() / 2f, cy = getHeight() / 2f;
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
            p.setShader(new RadialGradient(cx, cy, getWidth() * 0.48f, Color.argb(60, 255, 107, 94), Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawCircle(cx, cy, getWidth() * 0.48f, p);
            p.setShader(null);

            RectF phone = new RectF(cx - GlassKit.dp(getContext(), 27), cy - GlassKit.dp(getContext(), 48),
                    cx + GlassKit.dp(getContext(), 27), cy + GlassKit.dp(getContext(), 48));
            p.setColor(GlassKit.dark ? Color.argb(90, 255, 255, 255) : Color.argb(170, 255, 255, 255));
            p.setStyle(Paint.Style.FILL);
            canvas.drawRoundRect(phone, GlassKit.dp(getContext(), 11), GlassKit.dp(getContext(), 11), p);
            p.setStyle(Paint.Style.STROKE);
            p.setStrokeWidth(GlassKit.dp(getContext(), 2));
            p.setColor(GlassKit.colSub());
            canvas.drawRoundRect(phone, GlassKit.dp(getContext(), 11), GlassKit.dp(getContext(), 11), p);

            p.setColor(Color.rgb(255, 98, 88));
            p.setStrokeWidth(GlassKit.dp(getContext(), 4.5f));
            p.setStrokeCap(Paint.Cap.ROUND);
            float d = GlassKit.dp(getContext(), 38);
            canvas.drawLine(cx - d * 0.85f, cy - d * 0.85f, cx + d * 0.85f, cy + d * 0.85f, p);
        }
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        AppI18n.load(this);
        GlassKit.dark = getSharedPreferences("tcast_prefs", Context.MODE_PRIVATE).getBoolean("dark_mode", true);
        modelSummary = DeviceGate.safeDeviceSummary(this);

        setupEdgeToEdgeWindow();
        setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED);

        buildShell();
        setContentView(rootFrame);

        // Branded startup animation right at launch (tablet enters directly, never a bare abrupt page)
        showSplash();

        syncSpecialStrings();

        log("[门禁] " + modelSummary);
        worker.execute(() -> {
            DeviceGate.SpoofResult sr = DeviceGate.checkSpoof(MainActivity.this);
            mainHandler.post(() -> {
                isSpoof = sr.spoofed;
                spoofReason = sr.reason;
                spoofChecked = true;
                lastGuess = DeviceGate.classifyLocal(MainActivity.this);
                applyGuessToFormCodes(lastGuess.form, lastGuess.sourceCode, lastGuess.isTriFold);
                // Kick off online verification of model code -> form (Wikipedia exact quoted search, cached)
                DeviceGate.lookupModelOnlineAsync(MainActivity.this, (form, sourceCode, tri) -> {
                    mainHandler.post(() -> {
                        webForm = form;
                        webSource = sourceCode;
                        evaluateGate();
                    });
                });
                evaluateGate();
            });
        });

        // Seed initial form immediately (fast local DB before spoof thread finishes)
        lastGuess = DeviceGate.classifyLocal(this);
        applyGuessToFormCodes(lastGuess.form, lastGuess.sourceCode, lastGuess.isTriFold);

        foldMonitor = new FoldMonitor(this, (state, detail, hasHingeEvidence) -> {
            lastFoldState = state;
            lastFoldDetail = detail;
            lastHingeEvidence = hasHingeEvidence;
            if (spoofChecked) evaluateGate();
        });
        foldMonitor.start();

        mainHandler.postDelayed(keepAliveTask, 10000);
        mainHandler.postDelayed(gateTickRunnable, 1500);
    }

    private void setupEdgeToEdgeWindow() {
        android.view.Window w = getWindow();
        w.setStatusBarColor(Color.TRANSPARENT);
        w.setNavigationBarColor(GlassKit.dark ? Color.argb(180, 10, 16, 32) : Color.argb(200, 236, 243, 253));
        if (Build.VERSION.SDK_INT >= 29) {
            w.setNavigationBarContrastEnforced(false);
        }
        int flags = View.SYSTEM_UI_FLAG_LAYOUT_STABLE | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION;
        if (!GlassKit.dark) {
            flags |= View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
        }
        w.getDecorView().setSystemUiVisibility(flags);
        if (Build.VERSION.SDK_INT >= 28) {
            try {
                android.view.WindowManager.LayoutParams lp = w.getAttributes();
                lp.layoutInDisplayCutoutMode = android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
                w.setAttributes(lp);
            } catch (Throwable ignored) { }
        }
    }

    private void applyGuessToFormCodes(String form, String sourceCode, boolean tri) {
        if (form != null) formCode = form;
        if (sourceCode != null) formSource = sourceCode;
        isTriFold = tri || "trifold".equals(formCode);
    }

    // ---------------- Gate state machine ----------------
    private void evaluateGate() {
        if (destroyed || rootFrame == null) return;
        int prev = gateKind;

        if (!spoofChecked) {
            gateKind = GK_CHECKING;
        } else if (isSpoof) {
            gateKind = GK_SPOOF;
        } else {
            DeviceGate.FormGuess localNow = DeviceGate.classifyLocal(this);
            String effForm = webForm != null ? webForm : localNow.form;
            String effSrc = webForm != null ? webSource : localNow.sourceCode;
            applyGuessToFormCodes(effForm, effSrc, localNow.isTriFold);

            boolean hingeNowFlat = lastFoldState == FoldMonitor.HINGE_FLAT
                    && (foldMonitor == null || foldMonitor.hingeCount <= 1 || foldMonitor.allHingesFlat);
            boolean triByHardware = (foldMonitor != null && foldMonitor.hingeCount >= 2);
            if (triByHardware) isTriFold = true;
            if (localNow.isTriFold || DeviceGate.FORM_TRIFOLD.equals(effForm)) isTriFold = true;

            if (hingeNowFlat) {
                gateKind = GK_ALLOWED;
            } else if (lastFoldState == FoldMonitor.HINGE_PARTIAL || lastHingeEvidence) {
                gateKind = GK_NEED_OPEN;
            } else if (DeviceGate.FORM_FOLD.equals(effForm) || DeviceGate.FORM_TRIFOLD.equals(effForm) || isTriFold) {
                // Known foldable on outer screen / hinge momentarily not exposed -> still fold prompt, never slab!
                gateKind = GK_NEED_OPEN;
            } else if (DeviceGate.FORM_TABLET.equals(effForm) || DeviceGate.FORM_PC.equals(effForm)) {
                gateKind = GK_ALLOWED;
            } else {
                gateKind = GK_SLAB;
            }
        }

        applyGateOrientation(gateKind);

        boolean showMain = gateKind == GK_ALLOWED;
        pageMain.setVisibility(showMain ? View.VISIBLE : View.GONE);
        pageGate.setVisibility(showMain ? View.GONE : View.VISIBLE);

        if (showMain) {
            stopUnfoldAnim();
            int bucket = currentLayoutBucket();
            if (!mainBuilt || mainLayoutBucket != bucket) {
                rebuildMainPage();
            } else {
                updateStatusWidgets();
            }
            if (prev != GK_ALLOWED && splashOverlay != null && !splashVisible) {
                showSplash();
            }
        } else {
            stopSplashIfGateBlocks();
            if (gateKind != lastBuiltGateKind || isTriFold != lastBuiltGateTri || lastBuiltGateLangRev != langRev) {
                rebuildGatePage();
            }
        }

        if (prev != gateKind) {
            log("[门禁] " + gateKindNameForLog(gateKind) + " · form=" + formCode + " src=" + formSource);
        }
    }


    private String gateKindNameForLog(int k) {
        switch (k) {
            case GK_ALLOWED: return "进入主界面";
            case GK_NEED_OPEN: return "折叠未展开锁屏提示";
            case GK_SLAB: return "直板不支持";
            case GK_SPOOF: return "环境伪装拦截";
            default: return "检测中";
        }
    }

    private void applyGateOrientation(int kind) {
        try {
            int target = kind == GK_ALLOWED ? ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED : ActivityInfo.SCREEN_ORIENTATION_PORTRAIT;
            if (getRequestedOrientation() != target) setRequestedOrientation(target);
        } catch (Throwable ignored) { }
    }

    // ---------------- Shell & Language menu ----------------
    private void buildShell() {
        rootFrame = new FrameLayout(this);
        auroraBg = new AuroraBackground(this);
        rootFrame.addView(auroraBg, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        contentWrap = new FrameLayout(this);
        contentWrap.setOnApplyWindowInsetsListener((v, insets) -> {
            int top = insets.getSystemWindowInsetTop();
            int bottom = insets.getSystemWindowInsetBottom();
            int left = insets.getSystemWindowInsetLeft();
            int right = insets.getSystemWindowInsetRight();
            if (Build.VERSION.SDK_INT >= 28) {
                DisplayCutout cut = insets.getDisplayCutout();
                if (cut != null) {
                    top = Math.max(top, cut.getSafeInsetTop());
                    bottom = Math.max(bottom, cut.getSafeInsetBottom());
                    left = Math.max(left, cut.getSafeInsetLeft());
                    right = Math.max(right, cut.getSafeInsetRight());
                }
            }
            v.setPadding(left, top, right, bottom);
            return insets;
        });
        rootFrame.addView(contentWrap, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        pageMain = new FrameLayout(this);
        pageGate = new FrameLayout(this);
        contentWrap.addView(pageMain, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        contentWrap.addView(pageGate, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        pageMain.setVisibility(View.GONE);
        pageGate.setVisibility(View.VISIBLE);

        // Language dropdown overlay sits above everything
        langMenuOverlay = new FrameLayout(this);
        langMenuOverlay.setVisibility(View.GONE);
        langMenuOverlay.setElevation(GlassKit.dp(this, 30));
        rootFrame.addView(langMenuOverlay, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        // Splash overlay
        splashOverlay = buildSplashView();
        splashOverlay.setVisibility(View.GONE);
        rootFrame.addView(splashOverlay, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
    }

    private String modeTitleText() {
        int i = modeIdx;
        return AppI18n.t("mode_label") + AppI18n.t(i == 1 ? "mode_plain" : (i == 2 ? "mode_enc" : "mode_auto"));
    }

    private void syncSpecialStrings() {
        modeLabels[0] = AppI18n.t("mode_label") + AppI18n.t("mode_auto");
        modeLabels[1] = AppI18n.t("mode_label") + AppI18n.t("mode_plain");
        modeLabels[2] = AppI18n.t("mode_label") + AppI18n.t("mode_enc");
        GlassKit.strEmpty = AppI18n.t("apps_sub");
        GlassKit.strLaunch = AppI18n.t("launch");
    }

    private GlassKit.GlassButton langTriggerBtn() {
        GlassKit.GlassButton b = new GlassKit.GlassButton(this, AppI18n.curBadge() + " ▾", 0);
        b.textSizeSp = 12;
        b.setTag("special:lang");
        b.setClickCallback(v -> toggleLangMenu());
        redrawViews.add(b);
        return b;
    }

    private void toggleLangMenu() {
        if (langMenuOverlay.getVisibility() == View.VISIBLE) hideLangMenu();
        else showLangMenu();
    }

    private void showLangMenu() {
        populateLangMenuContent();
        langMenuOverlay.setVisibility(View.VISIBLE);
        langMenuOverlay.bringToFront();
    }

    private void hideLangMenu() {
        if (langMenuOverlay != null) langMenuOverlay.setVisibility(View.GONE);
    }

    private void populateLangMenuContent() {
        langMenuOverlay.removeAllViews();
        View scrim = new View(this);
        scrim.setBackgroundColor(Color.argb(48, 3, 8, 20));
        scrim.setOnClickListener(v -> hideLangMenu());
        langMenuOverlay.addView(scrim, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        LinearLayout menu = new LinearLayout(this);
        menu.setOrientation(LinearLayout.VERTICAL);
        menu.setPadding(GlassKit.dp(this, 6), GlassKit.dp(this, 6), GlassKit.dp(this, 6), GlassKit.dp(this, 6));

        GradientDrawable bg = new GradientDrawable();
        bg.setColor(GlassKit.dark ? Color.argb(242, 28, 28, 34) : Color.argb(237, 255, 255, 255));
        bg.setCornerRadius(GlassKit.dp(this, 14));
        bg.setStroke(GlassKit.dp(this, 1), GlassKit.dark ? Color.argb(31, 255, 255, 255) : Color.argb(20, 0, 0, 0));
        menu.setBackground(bg);
        menu.setOutlineProvider(new ViewOutlineProvider() {
            @Override
            public void getOutline(View view, android.graphics.Outline outline) {
                outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), GlassKit.dp(view.getContext(), 14));
            }
        });
        menu.setElevation(GlassKit.dp(this, 24));

        int fg = GlassKit.dark ? Color.rgb(245, 245, 247) : Color.rgb(29, 29, 31);
        int sub = GlassKit.dark ? Color.rgb(155, 162, 178) : Color.rgb(110, 116, 132);

        menu.addView(langRow(AppI18n.t("lang_auto"), "", AppI18n.getMode() == AppI18n.AUTO, fg, sub,
                v -> chooseLang(AppI18n.AUTO)), lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 0));

        View div = new View(this);
        div.setBackgroundColor(GlassKit.dark ? Color.argb(36, 255, 255, 255) : Color.argb(22, 0, 0, 0));
        menu.addView(div, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, 1, 0, 4, 4, 4, 4));

        MaxHeightScrollView msv = new MaxHeightScrollView(this, GlassKit.dp(this, 372));
        LinearLayout list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        for (AppI18n.LangItem it : AppI18n.SITE_LANGS) {
            final int m = it.mode;
            list.addView(langRow(it.nativeName, it.tag, AppI18n.getMode() == it.mode, fg, sub,
                    v -> chooseLang(m)), lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 2));
        }
        msv.addView(list, new ScrollView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        menu.addView(msv, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        int menuW = GlassKit.dp(this, 256);
        FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(menuW, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP | Gravity.END);
        lp.setMargins(0, GlassKit.dp(this, 54), GlassKit.dp(this, 18), 0);
        langMenuOverlay.addView(menu, lp);
    }

    private LinearLayout langRow(String left, String tag, boolean on, int fg, int sub, View.OnClickListener click) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setMinimumHeight(GlassKit.dp(this, 44));
        row.setPadding(GlassKit.dp(this, 11), GlassKit.dp(this, 8), GlassKit.dp(this, 11), GlassKit.dp(this, 8));

        GradientDrawable rbg = new GradientDrawable();
        rbg.setCornerRadius(GlassKit.dp(this, 9));
        rbg.setColor(on ? (GlassKit.dark ? Color.argb(26, 255, 255, 255) : Color.argb(15, 0, 0, 0)) : Color.TRANSPARENT);
        row.setBackground(rbg);
        row.setClickable(true);
        row.setFocusable(true);

        TextView lt = new TextView(this);
        lt.setText(left);
        lt.setTextSize(13);
        lt.setTextColor(fg);
        if (on) lt.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        lt.setSingleLine(true);
        row.addView(lt, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));

        if (tag.length() > 0) {
            TextView tt = new TextView(this);
            tt.setText(tag);
            tt.setTextSize(10);
            tt.setTypeface(android.graphics.Typeface.MONOSPACE);
            tt.setTextColor(sub);
            LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            tlp.setMargins(GlassKit.dp(this, 8), 0, on ? GlassKit.dp(this, 8) : 0, 0);
            row.addView(tt, tlp);
        }
        if (on) {
            TextView ck = new TextView(this);
            ck.setText("✓");
            ck.setTextSize(12);
            ck.setTextColor(sub);
            row.addView(ck, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        }
        row.setOnClickListener(click);
        return row;
    }

    private void chooseLang(int m) {
        AppI18n.setMode(this, m);
        langRev++;
        syncSpecialStrings();
        refreshAllTexts(rootFrame);
        updateStatusWidgets();
        appListInvalidateSafe();
        hideLangMenu();
        // Gate form/source summary line and menu trigger badges refresh
        refreshFormSummaryTexts(rootFrame);
        if (gateKind != GK_ALLOWED) rebuildGatePage();
    }

    private void appListInvalidateSafe() {
        if (appList != null) appList.invalidate();
    }

    @SuppressWarnings("unchecked")
    private void refreshAllTexts(View v) {
        if (v == null) return;
        Object tag = v.getTag();
        if (tag instanceof String) {
            String ts = (String) tag;
            if (ts.startsWith("k:")) {
                String val = AppI18n.t(ts.substring(2));
                if (v instanceof GlassKit.GlassButton) {
                    ((GlassKit.GlassButton) v).text = val;
                    v.invalidate();
                } else if (v instanceof TextView) {
                    ((TextView) v).setText(val);
                }
            } else if (ts.startsWith("kh:") && v instanceof GlassKit.GlassInput) {
                ((GlassKit.GlassInput) v).edit.setHint(AppI18n.t(ts.substring(3)));
            } else if (ts.equals("special:mode") && v instanceof GlassKit.GlassButton) {
                ((GlassKit.GlassButton) v).text = modeTitleText();
                v.invalidate();
            } else if (ts.equals("special:theme") && v instanceof GlassKit.GlassButton) {
                GlassKit.GlassButton b = (GlassKit.GlassButton) v;
                b.text = GlassKit.dark ? AppI18n.t("theme_light") : AppI18n.t("theme_dark");
                v.invalidate();
            } else if (ts.startsWith("segbtn:") && v instanceof TextView) {
                String rest = ts.substring(7);
                int colon = rest.indexOf(':');
                if (colon > 0) {
                    int target = Integer.parseInt(rest.substring(0, colon));
                    String k = rest.substring(colon + 1);
                    boolean sel = narrowTab == target || (segBarTwoMode && target == 1 && narrowTab != 2);
                    ((TextView) v).setText(AppI18n.t(k));
                    ((TextView) v).setTextColor(sel ? Color.WHITE : GlassKit.colText());
                    GradientDrawable sg = new GradientDrawable();
                    sg.setCornerRadius(GlassKit.dp(this, 11));
                    sg.setColor(sel ? Color.rgb(26, 130, 255) : Color.TRANSPARENT);
                    v.setBackground(sg);
                }
            } else if (ts.equals("special:unfold_badge") && v instanceof TextView) {
                ((TextView) v).setText(AppI18n.t("unfold_badge") + (isTriFold ? (" · " + AppI18n.t("form_trifold")) : ""));
            } else if (ts.equals("special:lang") && v instanceof GlassKit.GlassButton) {
                ((GlassKit.GlassButton) v).text = AppI18n.curBadge() + " ▾";
                v.invalidate();
            }
        }
        if (v instanceof ViewGroup) {
            ViewGroup vg = (ViewGroup) v;
            for (int i = 0; i < vg.getChildCount(); i++) refreshAllTexts(vg.getChildAt(i));
        }
    }

    private String formLabelText() {
        String k = "form_slab";
        if (DeviceGate.FORM_TRIFOLD.equals(formCode) || isTriFold) k = "form_trifold";
        else if (DeviceGate.FORM_FOLD.equals(formCode)) k = "form_fold";
        else if (DeviceGate.FORM_TABLET.equals(formCode)) k = "form_tablet";
        else if (DeviceGate.FORM_PC.equals(formCode)) k = "form_pc";
        return AppI18n.t(k);
    }

    private String sourceLabelText() {
        String k = "src_sys";
        if ("local".equals(formSource)) k = "src_local";
        else if ("web".equals(formSource)) k = "src_web";
        else if ("phys".equals(formSource)) k = "src_phys";
        return AppI18n.t(k);
    }

    private void refreshFormSummaryTexts(View v) {
        if (v == null) return;
        Object tag = v.getTag();
        if ("special:formline".equals(tag) && v instanceof TextView) {
            ((TextView) v).setText(AppI18n.t("form_prefix") + formLabelText() + "  ·  " + AppI18n.t("source_prefix") + sourceLabelText());
        }
        if (v instanceof ViewGroup) {
            ViewGroup vg = (ViewGroup) v;
            for (int i = 0; i < vg.getChildCount(); i++) refreshFormSummaryTexts(vg.getChildAt(i));
        }
    }

    // ---------------- Gate pages ----------------
    private void rebuildGatePage() {
        lastBuiltGateKind = gateKind;
        lastBuiltGateTri = isTriFold;
        lastBuiltGateLangRev = langRev;
        stopUnfoldAnim();

        pageGate.removeAllViews();
        FrameLayout wrap = new FrameLayout(this);
        wrap.setBackgroundColor(Color.TRANSPARENT);

        ScrollView sv = new ScrollView(this);
        sv.setFillViewport(true);
        sv.setVerticalScrollBarEnabled(false);
        GateCenterBox box = new GateCenterBox(this);
        sv.addView(box, new ScrollView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        GlassKit.GlassCard card = new GlassKit.GlassCard(this);
        card.radiusDp = 30f;
        int cardPad = GlassKit.dp(this, 8);
        card.setPadding(cardPad, cardPad, cardPad, cardPad);
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setGravity(Gravity.CENTER_HORIZONTAL);
        int cp = GlassKit.dp(this, 24);
        col.setPadding(cp, cp, cp, cp - GlassKit.dp(this, 4));

        // Brand row
        LinearLayout brand = new LinearLayout(this);
        brand.setOrientation(LinearLayout.HORIZONTAL);
        brand.setGravity(Gravity.CENTER_VERTICAL);
        TextView logoT = new TextView(this);
        logoT.setText("T");
        logoT.setTextSize(17);
        logoT.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        logoT.setTextColor(Color.WHITE);
        logoT.setGravity(Gravity.CENTER);
        GradientDrawable lgBg = new GradientDrawable(GradientDrawable.Orientation.TL_BR, new int[]{Color.rgb(59, 192, 255), Color.rgb(8, 100, 255)});
        lgBg.setCornerRadius(GlassKit.dp(this, 9));
        logoT.setBackground(lgBg);
        brand.addView(logoT, lpMargin(GlassKit.dp(this, 30), GlassKit.dp(this, 30), 0, 0, 0, 0, 0));
        TextView bName = new TextView(this);
        bName.setText("T-Cast");
        bName.setTextSize(16);
        bName.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        bName.setTextColor(GlassKit.colText());
        LinearLayout.LayoutParams bnlp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        bnlp.setMargins(GlassKit.dp(this, 8), 0, 0, 0);
        brand.addView(bName, bnlp);
        col.addView(brand, lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 14));

        if (gateKind == GK_CHECKING) {
            ProgressBar pb = new ProgressBar(this);
            if (Build.VERSION.SDK_INT >= 21) pb.setIndeterminateTintList(android.content.res.ColorStateList.valueOf(GlassKit.ACCENT_BLUE));
            col.addView(pb, lpMargin(GlassKit.dp(this, 42), GlassKit.dp(this, 42), 0, 8, 0, 0, 16));
            addKeyLabel(col, "gate_checking", 17, 0, 0, 18);
        } else if (gateKind == GK_SLAB) {
            SlabArtView art = new SlabArtView(this);
            col.addView(art, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 122), 0, 0, 0, 0, 12));
            addKeyLabel(col, "slab_title", 25, 0, 0, 10).setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
            TextView st = col.getChildAt(col.getChildCount() - 1) instanceof TextView ? (TextView) col.getChildAt(col.getChildCount() - 1) : null;
            if (st != null) st.setGravity(Gravity.CENTER);
            addKeyLabel(col, "slab_sub", 13, 1, 0, 16).setGravity(Gravity.CENTER);
        } else if (gateKind == GK_SPOOF) {
            TextView warn = GlassKit.label(this, "!", 30, Color.rgb(255, 176, 32), true);
            warn.setGravity(Gravity.CENTER);
            GradientDrawable wb = new GradientDrawable();
            wb.setShape(GradientDrawable.OVAL);
            wb.setColor(Color.argb(36, 255, 176, 32));
            warn.setBackground(wb);
            col.addView(warn, lpMargin(GlassKit.dp(this, 72), GlassKit.dp(this, 72), 0, 4, 0, 0, 16));
            addKeyLabel(col, "spoof_title", 21, 0, 0, 10).setGravity(Gravity.CENTER);
            TextView sr = GlassKit.label(this, spoofReason, 13, GlassKit.colSub(), false);
            sr.setGravity(Gravity.CENTER);
            subLabels.add(sr);
            col.addView(sr, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 16));
        } else if (gateKind == GK_NEED_OPEN) {
            UnfoldAnimView uv = new UnfoldAnimView(this);
            uv.triFold = isTriFold;
            activeUnfoldView = uv;
            col.addView(uv, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 146), 0, 0, 0, 0, 6));
            TextView badge = GlassKit.label(this, AppI18n.t("unfold_badge") + (isTriFold ? (" · " + AppI18n.t("form_trifold")) : ""), 11, GlassKit.ACCENT_CYAN, true);
            badge.setTag("special:unfold_badge");
            badge.setGravity(Gravity.CENTER);
            subLabels.add(badge);
            col.addView(badge, lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 8));
            addKeyLabel(col, "fold_need_open", 24, 0, 0, 10).setGravity(Gravity.CENTER);
            addKeyLabel(col, "fold_need_open_sub", 13, 1, 0, 14).setGravity(Gravity.CENTER);
            addKeyLabel(col, "gate_note_hinge", 11, 2, 0, 16).setGravity(Gravity.CENTER);
        }

        // Recheck button
        GlassKit.GlassButton recheck = btnK("recheck", 1, 40, () -> {
            recheckGateNow();
        });
        LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(GlassKit.dp(this, 156), GlassKit.dp(this, 40));
        rlp.setMargins(0, 0, 0, GlassKit.dp(this, 16));
        col.addView(recheck, rlp);

        View div = new View(this);
        div.setBackgroundColor(GlassKit.dark ? Color.argb(36, 255, 255, 255) : Color.argb(22, 0, 0, 0));
        col.addView(div, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, 1, 0, 0, 0, 0, 12));

        TextView fl = GlassKit.label(this, "", 11, GlassKit.colSub(), false);
        fl.setTag("special:formline");
        fl.setGravity(Gravity.CENTER);
        subLabels.add(fl);
        col.addView(fl, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 6));
        refreshFormSummaryTexts(col);

        TextView ms = GlassKit.label(this, modelSummary, 10.5f, GlassKit.colDim(), false);
        ms.setGravity(Gravity.CENTER);
        ms.setTypeface(android.graphics.Typeface.MONOSPACE);
        ms.setMaxLines(2);
        dimLabels.add(ms);
        col.addView(ms, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 0));

        card.addView(col, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        box.addView(card, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        wrap.addView(sv, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        // Top-right language selector available on gate screens too
        GlassKit.GlassButton lb = langTriggerBtn();
        FrameLayout.LayoutParams llp = new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, GlassKit.dp(this, 32), Gravity.TOP | Gravity.END);
        llp.setMargins(0, GlassKit.dp(this, 14), GlassKit.dp(this, 16), 0);
        wrap.addView(lb, llp);

        pageGate.addView(wrap, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        redrawViews.add(card);

        if (gateKind == GK_NEED_OPEN) startUnfoldAnim();
    }

    private void recheckGateNow() {
        spoofChecked = false;
        gateKind = GK_CHECKING;
        lastBuiltGateKind = -1;
        rebuildGatePage();
        worker.execute(() -> {
            DeviceGate.SpoofResult sr = DeviceGate.checkSpoof(MainActivity.this);
            mainHandler.post(() -> {
                isSpoof = sr.spoofed;
                spoofReason = sr.reason;
                spoofChecked = true;
                webForm = null;
                DeviceGate.lookupModelOnlineAsync(MainActivity.this, (form, sourceCode, tri) -> {
                    mainHandler.post(() -> {
                        webForm = form;
                        webSource = sourceCode;
                        evaluateGate();
                    });
                });
                evaluateGate();
            });
        });
    }

    private void startUnfoldAnim() {
        stopUnfoldAnim();
        unfoldAnimator = ValueAnimator.ofFloat(0f, 1f);
        unfoldAnimator.setDuration(4200);
        unfoldAnimator.setRepeatCount(ValueAnimator.INFINITE);
        unfoldAnimator.setInterpolator(null);
        unfoldAnimator.addUpdateListener(a -> {
            unfoldPhase = (float) a.getAnimatedValue();
            if (activeUnfoldView != null) {
                activeUnfoldView.phase = unfoldPhase;
                activeUnfoldView.invalidate();
            }
        });
        unfoldAnimator.start();
    }

    private void stopUnfoldAnim() {
        if (unfoldAnimator != null) {
            unfoldAnimator.cancel();
            unfoldAnimator = null;
        }
        activeUnfoldView = null;
    }

    // ---------------- Splash animation ----------------
    private FrameLayout buildSplashView() {
        FrameLayout wrap = new FrameLayout(this);
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setGravity(Gravity.CENTER_HORIZONTAL);

        FrameLayout logoBox = new FrameLayout(this);
        spRing = new View(this);
        GradientDrawable rg = new GradientDrawable();
        rg.setShape(GradientDrawable.OVAL);
        rg.setColor(Color.TRANSPARENT);
        rg.setStroke(GlassKit.dp(this, 2), Color.rgb(43, 140, 255));
        spRing.setBackground(rg);
        FrameLayout.LayoutParams ringLp = new FrameLayout.LayoutParams(GlassKit.dp(this, 150), GlassKit.dp(this, 150), Gravity.CENTER);
        logoBox.addView(spRing, ringLp);

        spLogo = new TextView(this);
        ((TextView) spLogo).setText("T");
        ((TextView) spLogo).setTextSize(46);
        ((TextView) spLogo).setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        ((TextView) spLogo).setTextColor(Color.WHITE);
        ((TextView) spLogo).setGravity(Gravity.CENTER);
        GradientDrawable lg = new GradientDrawable(GradientDrawable.Orientation.TL_BR, new int[]{Color.rgb(59, 192, 255), Color.rgb(106, 59, 255)});
        lg.setCornerRadius(GlassKit.dp(this, 26));
        spLogo.setBackground(lg);
        spLogo.setElevation(GlassKit.dp(this, 10));
        logoBox.addView(spLogo, new FrameLayout.LayoutParams(GlassKit.dp(this, 92), GlassKit.dp(this, 92), Gravity.CENTER));

        col.addView(logoBox, lpMargin(GlassKit.dp(this, 170), GlassKit.dp(this, 170), 0, 0, 0, 0, 18));

        spTitle = GlassKit.label(this, "T-Cast", 34, GlassKit.colText(), true);
        spTitle.setGravity(Gravity.CENTER);
        col.addView(spTitle, lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 8));

        spSub = GlassKit.label(this, AppI18n.t("splash_sub"), 14, GlassKit.colSub(), false);
        spSub.setTag("k:splash_sub");
        spSub.setGravity(Gravity.CENTER);
        subLabels.add(spSub);
        col.addView(spSub, lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 28));

        FrameLayout barTrack = new FrameLayout(this);
        GradientDrawable tg = new GradientDrawable();
        tg.setColor(Color.argb(40, 120, 150, 220));
        tg.setCornerRadius(GlassKit.dp(this, 2));
        barTrack.setBackground(tg);

        spBarFill = new View(this);
        GradientDrawable fg = new GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT, new int[]{Color.rgb(59, 192, 255), Color.rgb(106, 59, 255)});
        fg.setCornerRadius(GlassKit.dp(this, 2));
        spBarFill.setBackground(fg);
        spBarFill.setPivotX(0f);
        barTrack.addView(spBarFill, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        col.addView(barTrack, lpMargin(GlassKit.dp(this, 180), GlassKit.dp(this, 4), 0, 0, 0, 0, 0));

        wrap.addView(col, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER));
        wrap.setBackgroundColor(GlassKit.dark ? Color.rgb(7, 13, 27) : Color.rgb(237, 243, 252));
        return wrap;
    }

    private void showSplash() {
        if (splashOverlay == null || destroyed) return;
        stopSplashAnim();
        syncSpecialStrings();
        spSub.setText(AppI18n.t("splash_sub"));
        spSub.setTextColor(GlassKit.colSub());
        spTitle.setTextColor(GlassKit.colText());
        splashOverlay.setVisibility(View.VISIBLE);
        splashOverlay.bringToFront();
        splashOverlay.setAlpha(1f);
        splashVisible = true;

        spLogo.setScaleX(0.55f); spLogo.setScaleY(0.55f);
        spRing.setScaleX(0.8f); spRing.setScaleY(0.8f); spRing.setAlpha(0.85f);
        spTitle.setAlpha(0f); spSub.setAlpha(0f);
        spBarFill.setScaleX(0.05f);

        splashAnimator = ValueAnimator.ofFloat(0f, 1f);
        splashAnimator.setDuration(1550);
        splashAnimator.setInterpolator(new DecelerateInterpolator());
        splashAnimator.addUpdateListener(a -> {
            float t = (float) a.getAnimatedValue();
            float iconT = Math.min(1f, t / 0.62f);
            spLogo.setScaleX(0.55f + 0.45f * iconT);
            spLogo.setScaleY(0.55f + 0.45f * iconT);
            float ringT = Math.min(1f, t / 0.85f);
            spRing.setScaleX(0.8f + 0.8f * ringT);
            spRing.setScaleY(0.8f + 0.8f * ringT);
            spRing.setAlpha(0.85f * (1f - ringT));
            float textT = Math.max(0f, Math.min(1f, (t - 0.14f) / 0.55f));
            spTitle.setAlpha(textT);
            spSub.setAlpha(textT);
            spBarFill.setScaleX(0.05f + 0.95f * t);
        });
        splashAnimator.start();

        mainHandler.postDelayed(() -> {
            if (!splashVisible || splashOverlay == null) return;
            splashOverlay.animate().alpha(0f).setDuration(260).withEndAction(() -> {
                if (splashOverlay != null) {
                    splashOverlay.setVisibility(View.GONE);
                    splashOverlay.setAlpha(1f);
                }
                splashVisible = false;
            }).start();
        }, 1580);
    }

    private void stopSplashAnim() {
        if (splashAnimator != null) {
            splashAnimator.cancel();
            splashAnimator = null;
        }
    }

    private void stopSplashIfGateBlocks() {
        if (splashVisible && gateKind != GK_ALLOWED && splashOverlay != null) {
            stopSplashAnim();
            splashOverlay.animate().cancel();
            splashOverlay.setVisibility(View.GONE);
            splashOverlay.setAlpha(1f);
            splashVisible = false;
        }
    }

    // ---------------- Main page (responsive: 3-col / 2-col / tabbed, tri-fold & fold ready) ----------------
    private int currentLayoutBucket() {
        int wDp = getResources().getConfiguration().screenWidthDp;
        if (wDp <= 0) wDp = 1000;
        if (wDp >= 1020) return 3;
        if (wDp >= 680) return 2;
        return 1;
    }

    private void captureInputs() {
        try {
            if (ipInput != null) savedIp = ipInput.edit.getText().toString();
            if (portInput != null) savedPort = portInput.edit.getText().toString();
            if (macInput != null) savedMac = macInput.edit.getText().toString();
            if (pkgInput != null) savedPkg = pkgInput.edit.getText().toString();
            if (urlInput != null) savedUrl = urlInput.edit.getText().toString();
            if (appList != null) {
                savedApps.clear();
                savedApps.addAll(appList.packages);
                savedSelectedPkg = appList.selected;
            }
        } catch (Throwable ignored) { }
    }

    private void rebuildMainPage() {
        captureInputs();
        clearLabelListsForSlot(pageMain);
        pageMain.removeAllViews();
        mainLayoutBucket = currentLayoutBucket();
        mainBuilt = true;

        LinearLayout columnRoot = new LinearLayout(this);
        columnRoot.setOrientation(LinearLayout.VERTICAL);
        int pad = GlassKit.dp(this, 14);
        columnRoot.setPadding(pad, pad - GlassKit.dp(this, 4), pad, pad);
        pageMainRoot = columnRoot;

        // Top bar
        LinearLayout topBar = new LinearLayout(this);
        topBar.setOrientation(LinearLayout.HORIZONTAL);
        topBar.setGravity(Gravity.CENTER_VERTICAL);

        TextView logoT = new TextView(this);
        logoT.setText("T");
        logoT.setTextSize(18);
        logoT.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        logoT.setTextColor(Color.WHITE);
        logoT.setGravity(Gravity.CENTER);
        GradientDrawable lgBg = new GradientDrawable(GradientDrawable.Orientation.TL_BR, new int[]{Color.rgb(59, 192, 255), Color.rgb(8, 100, 255)});
        lgBg.setCornerRadius(GlassKit.dp(this, 10));
        logoT.setBackground(lgBg);
        topBar.addView(logoT, lpMargin(GlassKit.dp(this, 36), GlassKit.dp(this, 36), 0, 0, 0, 10, 0));

        TextView brand = GlassKit.label(this, AppI18n.t("app_title"), 16, GlassKit.colText(), true);
        brand.setTag("k:app_title");
        brand.setSingleLine(true);
        bodyLabels.add(brand);
        topBar.addView(brand, lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 0));

        statusPill = makePill(AppI18n.t("status_disconnected"));
        shapePill = makePill(formLabelText());
        LinearLayout.LayoutParams sp1 = lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, GlassKit.dp(this, 30), 0, 10, 0, 0, 0);
        topBar.addView(statusPill, sp1);
        if (mainLayoutBucket >= 2) {
            topBar.addView(shapePill, lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, GlassKit.dp(this, 30), 0, 6, 0, 0, 0));
        }

        topBar.addView(new View(this), lpMargin(0, 1, 1, 0, 0, 0, 0));

        if (mainLayoutBucket >= 2) {
            btnMode = btn("模式", 0, 32, this::cycleMode);
            btnMode.text = modeTitleText();
            btnMode.setTag("special:mode");
            btnMode.setMinimumWidth(GlassKit.dp(this, 104));
            LinearLayout.LayoutParams mbLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, GlassKit.dp(this, 34));
            mbLp.setMargins(GlassKit.dp(this, 6), 0, GlassKit.dp(this, 6), 0);
            topBar.addView(btnMode, mbLp);
        }

        GlassKit.GlassButton langB = langTriggerBtn();
        LinearLayout.LayoutParams ll = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, GlassKit.dp(this, 32));
        ll.setMargins(GlassKit.dp(this, 4), 0, GlassKit.dp(this, 4), 0);
        topBar.addView(langB, ll);

        btnTheme = btn(GlassKit.dark ? AppI18n.t("theme_light") : AppI18n.t("theme_dark"), 3, 34, () -> {
            GlassKit.dark = !GlassKit.dark;
            getSharedPreferences("tcast_prefs", Context.MODE_PRIVATE).edit().putBoolean("dark_mode", GlassKit.dark).apply();
            setupEdgeToEdgeWindow();
            applyThemeToUi();
            rebuildMainPage();
            if (gateKind != GK_ALLOWED) rebuildGatePage();
            if (splashOverlay != null) {
                ((ViewGroup) splashOverlay).removeAllViews();
                rootFrame.removeView(splashOverlay);
                splashOverlay = buildSplashView();
                splashOverlay.setVisibility(View.GONE);
                rootFrame.addView(splashOverlay);
            }
        });
        btnTheme.text = GlassKit.dark ? AppI18n.t("theme_light") : AppI18n.t("theme_dark");
        btnTheme.setTag("special:theme");
        btnTheme.setMinimumWidth(GlassKit.dp(this, 68));
        topBar.addView(btnTheme, lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, GlassKit.dp(this, 34), 0, 4, 0, 0, 0));

        columnRoot.addView(topBar, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 42), 0, 0, 0, 0, 8));

        LinearLayout.LayoutParams bodyLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1);
        if (mainLayoutBucket == 3) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            addWeightedCard(row, buildRemoteCard(), 30, 10);
            addWeightedCard(row, buildAppsCard(), 40, 10);
            addWeightedCard(row, buildConnCard(), 30, 0);
            columnRoot.addView(row, bodyLp);
        } else if (mainLayoutBucket == 2) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            addWeightedCard(row, buildRemoteCard(), 1, 10);
            LinearLayout rightCol = new LinearLayout(this);
            rightCol.setOrientation(LinearLayout.VERTICAL);
            rightCol.addView(segmentedTabs(true), lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 40), 0, 0, 0, 0, 8));
            FrameLayout slot = new FrameLayout(this);
            rightCol.addView(slot, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
            View rightCard = narrowTab == 2 ? buildConnCard() : buildAppsCard();
            slot.addView(rightCard);
            rightColTag = slot;
            LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1);
            row.addView(rightCol, rlp);
            columnRoot.addView(row, bodyLp);
        } else {
            LinearLayout col = new LinearLayout(this);
            col.setOrientation(LinearLayout.VERTICAL);
            col.addView(segmentedTabs(false), lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 40), 0, 0, 0, 0, 8));
            FrameLayout slot = new FrameLayout(this);
            rightColTag = slot;
            View c = narrowTab == 1 ? buildAppsCard() : (narrowTab == 2 ? buildConnCard() : buildRemoteCard());
            slot.addView(c);
            col.addView(slot, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
            columnRoot.addView(col, bodyLp);
        }

        pageMain.addView(pageMainRoot, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        applyThemeToUi();
        updateStatusWidgets();
        if (narrowTab != lastRenderedTab || mainLayoutBucket != lastRenderedBucket) {
            lastRenderedTab = narrowTab;
            lastRenderedBucket = mainLayoutBucket;
        }
    }

    private FrameLayout rightColTag;
    private int lastRenderedTab = -1, lastRenderedBucket = -1;

    private void switchTab(int idx) {
        narrowTab = idx;
        rebuildSegmentedOnly();
        // Refresh all seg button visual states
        if (segBarRef != null) {
            for (int i = 0; i < segBarRef.getChildCount(); i++) {
                View ch = segBarRef.getChildAt(i);
                Object tg = ch.getTag();
                if (tg instanceof String && ((String) tg).startsWith("segbtn:")) {
                    String rest = ((String) tg).substring(7);
                    int colon = rest.indexOf(':');
                    int target = Integer.parseInt(rest.substring(0, colon));
                    String k = rest.substring(colon + 1);
                    boolean sel = narrowTab == target || (segBarTwoMode && target == 1 && narrowTab != 2);
                    ((TextView) ch).setText(AppI18n.t(k));
                    ((TextView) ch).setTextColor(sel ? Color.WHITE : GlassKit.colText());
                    GradientDrawable sg = new GradientDrawable();
                    sg.setCornerRadius(GlassKit.dp(this, 11));
                    sg.setColor(sel ? Color.rgb(26, 130, 255) : Color.TRANSPARENT);
                    ch.setBackground(sg);
                }
            }
        }
    }

    private LinearLayout segBarRef;
    private boolean segBarTwoMode;

    private View segmentedTabs(boolean twoMode) {
        segBarTwoMode = twoMode;
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setPadding(GlassKit.dp(this, 4), GlassKit.dp(this, 4), GlassKit.dp(this, 4), GlassKit.dp(this, 4));
        bar.setBackground(makePillBg());
        segBarRef = bar;
        populateSegButtons(bar, twoMode);
        return bar;
    }

    private void rebuildSegmentedOnly() {
        if (segBarRef == null) return;
        segBarRef.removeAllViews();
        populateSegButtons(segBarRef, segBarTwoMode);
        // Rebind tab card content via switchTab-like refresh without touching narrowTab
        if (rightColTag != null) {
            captureInputs();
            clearLabelListsForSlot(rightColTag);
            rightColTag.removeAllViews();
            View c = segBarTwoMode ? (narrowTab == 2 ? buildConnCard() : buildAppsCard())
                    : (narrowTab == 1 ? buildAppsCard() : (narrowTab == 2 ? buildConnCard() : buildRemoteCard()));
            rightColTag.addView(c);
            updateStatusWidgets();
        }
    }

    private void populateSegButtons(LinearLayout bar, boolean twoMode) {
        String[] keys = twoMode ? new String[]{"tab_apps", "tab_conn"} : new String[]{"tab_remote", "tab_apps", "tab_conn"};
        int[] idxs = twoMode ? new int[]{1, 2} : new int[]{0, 1, 2};
        for (int i = 0; i < keys.length; i++) {
            final int target = idxs[i];
            boolean sel = narrowTab == target || (twoMode && target == 1 && narrowTab != 2);
            TextView t = GlassKit.label(this, AppI18n.t(keys[i]), 12, sel ? Color.WHITE : GlassKit.colText(), sel);
            t.setTag("segbtn:" + target + ":" + keys[i]);
            t.setGravity(Gravity.CENTER);
            GradientDrawable g = new GradientDrawable();
            g.setCornerRadius(GlassKit.dp(this, 11));
            g.setColor(sel ? Color.rgb(26, 130, 255) : Color.TRANSPARENT);
            t.setBackground(g);
            t.setOnClickListener(v -> switchTab(target));
            bar.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1));
        }
    }

    private void clearLabelListsForSlot(ViewGroup slot) {
        for (int i = 0; i < slot.getChildCount(); i++) {
            View child = slot.getChildAt(i);
            pruneLists(child);
        }
    }

    private void pruneLists(View v) {
        if (v instanceof TextView) {
            bodyLabels.remove(v); subLabels.remove(v); dimLabels.remove(v);
        }
        redrawViews.remove(v);
        if (v instanceof ViewGroup) {
            ViewGroup vg = (ViewGroup) v;
            for (int i = 0; i < vg.getChildCount(); i++) pruneLists(vg.getChildAt(i));
        }
    }

    private void clearLabelLists() {
        bodyLabels.clear();
        subLabels.clear();
        dimLabels.clear();
        redrawViews.clear();
        segBarRef = null;
    }

    private void addWeightedCard(LinearLayout row, View card, float weight, int rightMarginDp) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, weight);
        if (rightMarginDp > 0) lp.setMargins(0, 0, GlassKit.dp(this, rightMarginDp), 0);
        row.addView(card, lp);
    }

    private TextView addKeyLabel(LinearLayout parent, String key, float sp, int role, int topDp, int bottomDp) {
        TextView t = GlassKit.label(this, AppI18n.t(key), sp, role == 0 ? GlassKit.colText() : (role == 1 ? GlassKit.colSub() : GlassKit.colDim()), role == 0);
        t.setTag("k:" + key);
        t.setMaxLines(3);
        if (role == 0) bodyLabels.add(t);
        else if (role == 1) subLabels.add(t);
        else dimLabels.add(t);
        parent.addView(t, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, topDp, 0, bottomDp));
        return t;
    }

    private LinearLayout.LayoutParams lpMargin(int w, int h, float weight, int l, int t, int r, int b) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(w, h, weight);
        lp.setMargins(GlassKit.dp(this, l), GlassKit.dp(this, t), GlassKit.dp(this, r), GlassKit.dp(this, b));
        return lp;
    }

    private GlassKit.GlassButton btn(String text, int kind, int hDp, Runnable onClick) {
        GlassKit.GlassButton b = new GlassKit.GlassButton(this, text, kind);
        b.textSizeSp = 12;
        b.setMinimumHeight(GlassKit.dp(this, hDp));
        b.setClickCallback(v -> onClick.run());
        redrawViews.add(b);
        return b;
    }

    private GlassKit.GlassButton btnK(String key, int kind, int hDp, Runnable onClick) {
        GlassKit.GlassButton b = btn(AppI18n.t(key), kind, hDp, onClick);
        b.setTag("k:" + key);
        return b;
    }

    private GlassKit.GlassButton makeBtn(String text, int kind, java.util.function.Consumer<GlassKit.GlassButton> cb) {
        GlassKit.GlassButton b = new GlassKit.GlassButton(this, text, kind);
        b.textSizeSp = 12;
        b.setClickCallback(v -> cb.accept((GlassKit.GlassButton) v));
        redrawViews.add(b);
        return b;
    }

    private GlassKit.GlassButton makeKeyBtn(String key, int kind, java.util.function.Consumer<GlassKit.GlassButton> cb) {
        GlassKit.GlassButton b = makeBtn(AppI18n.t(key), kind, cb);
        b.setTag("k:" + key);
        return b;
    }

    private GlassKit.GlassButton holdBtn(String key, String remoteKey) {
        GlassKit.GlassButton b = new GlassKit.GlassButton(this, AppI18n.t(key), 0);
        b.textSizeSp = 12;
        b.setTag("k:" + key);
        redrawViews.add(b);
        final android.os.Handler h = new Handler(Looper.getMainLooper());
        final boolean[] active = new boolean[]{false};
        final Runnable[] task = new Runnable[1];
        b.setOnTouchListener((v, e) -> {
            int a = e.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) {
                active[0] = true;
                sendKeyFast(remoteKey);
                task[0] = () -> { if (active[0]) { sendKeyFast(remoteKey); h.postDelayed(task[0], 110); } };
                h.postDelayed(task[0], 360);
                return true;
            } else if (a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL) {
                active[0] = false;
                if (task[0] != null) h.removeCallbacks(task[0]);
                return false; // let GlassButton handle release bounce
            }
            return false;
        });
        return b;
    }

    private GlassKit.CircleKey circleKey(String icon, String key, boolean ok) {
        GlassKit.CircleKey k = new GlassKit.CircleKey(this, icon, key, ok);
        k.setRepeatable(!ok);
        k.setKeyListener(name -> sendKeyFast(name));
        redrawViews.add(k);
        return k;
    }

    private View buildRemoteCard() {
        GlassKit.GlassCard card = new GlassKit.GlassCard(this);
        ScrollView sv = new ScrollView(this);
        sv.setVerticalScrollBarEnabled(false);
        LinearLayout inner = new LinearLayout(this);
        inner.setOrientation(LinearLayout.VERTICAL);
        inner.setGravity(Gravity.CENTER_HORIZONTAL);

        LinearLayout hdr = new LinearLayout(this);
        hdr.setOrientation(LinearLayout.HORIZONTAL);
        hdr.setGravity(Gravity.CENTER_VERTICAL);
        TextView t = GlassKit.label(this, AppI18n.t("remote"), 16, GlassKit.colText(), true);
        t.setTag("k:remote");
        bodyLabels.add(t);
        hdr.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        TextView badge = GlassKit.label(this, "T", 11, Color.WHITE, true);
        badge.setGravity(Gravity.CENTER);
        GradientDrawable bgb = new GradientDrawable(GradientDrawable.Orientation.TL_BR, new int[]{Color.rgb(59, 192, 255), Color.rgb(8, 100, 255)});
        bgb.setCornerRadius(GlassKit.dp(this, 8));
        badge.setBackground(bgb);
        hdr.addView(badge, new LinearLayout.LayoutParams(GlassKit.dp(this, 28), GlassKit.dp(this, 28)));
        inner.addView(hdr, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 2));

        addKeyLabel(inner, "remote_sub", 11, 2, 0, 8);

        GlassKit.DPad dpad = new GlassKit.DPad(this);
        redrawViews.add(dpad);
        dpad.addView(circleKey("up", "up", false));
        dpad.addView(circleKey("left", "left", false));
        dpad.addView(circleKey("right", "right", false));
        dpad.addView(circleKey("down", "down", false));
        dpad.addView(circleKey("ok", "ok", true));
        LinearLayout.LayoutParams dpLp = new LinearLayout.LayoutParams(GlassKit.dp(this, 158), GlassKit.dp(this, 158));
        dpLp.setMargins(0, 0, 0, GlassKit.dp(this, 8));
        inner.addView(dpad, dpLp);

        LinearLayout r1 = rowOf();
        r1.addView(makeKeyBtn("key_back", 0, v -> sendKey("back")), lpWeightM(1, 36, 0, 6));
        r1.addView(makeKeyBtn("key_home", 0, v -> sendKey("home")), lpWeightM(1, 36, 3, 3));
        r1.addView(makeKeyBtn("key_menu", 0, v -> sendKey("menu")), lpWeightM(1, 36, 6, 0));
        inner.addView(r1, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 36), 0, 0, 0, 0, 6));

        LinearLayout r2 = rowOf();
        r2.addView(holdBtn("key_volup", "volup"), lpWeightM(1, 36, 0, 4));
        r2.addView(makeKeyBtn("key_power", 2, v -> sendKey("power")), lpWeightM(1, 36, 4, 4));
        r2.addView(holdBtn("key_voldown", "voldown"), lpWeightM(1, 36, 4, 0));
        inner.addView(r2, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 36), 0, 0, 0, 0, 6));

        LinearLayout r3 = rowOf();
        r3.addView(holdBtn("key_chup", "chup"), lpWeightM(1, 36, 0, 4));
        r3.addView(makeKeyBtn("key_mute", 0, v -> sendKey("mute")), lpWeightM(1, 36, 4, 4));
        r3.addView(holdBtn("key_chdown", "chdown"), lpWeightM(1, 36, 4, 0));
        inner.addView(r3, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 36), 0, 0, 0, 0, 4));

        addKeyLabel(inner, "remote_hint", 10.5f, 2, 2, 0).setGravity(Gravity.CENTER);

        sv.addView(inner, new ScrollView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        card.addView(sv, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        redrawViews.add(card);
        return card;
    }

    private LinearLayout rowOf() {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.HORIZONTAL);
        return l;
    }

    private LinearLayout.LayoutParams lpWeightM(float weight, int hDp, int l, int r) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, GlassKit.dp(this, hDp), weight);
        lp.setMargins(GlassKit.dp(this, l), 0, GlassKit.dp(this, r), 0);
        return lp;
    }

    private View buildAppsCard() {
        GlassKit.GlassCard card = new GlassKit.GlassCard(this);
        LinearLayout inner = new LinearLayout(this);
        inner.setOrientation(LinearLayout.VERTICAL);

        LinearLayout hdr = new LinearLayout(this);
        hdr.setOrientation(LinearLayout.HORIZONTAL);
        hdr.setGravity(Gravity.CENTER_VERTICAL);
        TextView t = GlassKit.label(this, AppI18n.t("apps_title"), 16, GlassKit.colText(), true);
        t.setTag("k:apps_title");
        bodyLabels.add(t);
        hdr.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        GlassKit.GlassButton rb = btnK("refresh_apps", 0, 30, this::refreshApps);
        rb.textSizeSp = 11;
        LinearLayout.LayoutParams rbp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, GlassKit.dp(this, 30));
        hdr.addView(rb, rbp);
        inner.addView(hdr, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 34), 0, 0, 0, 0, 8));

        appList = new GlassKit.AppListView(this);
        appList.packages.addAll(savedApps);
        appList.selected = savedSelectedPkg;
        appList.setListener(new GlassKit.AppListView.Listener() {
            @Override public void onSelect(String pkg) { pkgInput.edit.setText(pkg); savedPkg = pkg; }
            @Override public void onLaunch(String pkg) { launchApp(pkg); }
        });
        redrawViews.add(appList);
        LinearLayout.LayoutParams allp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1);
        allp.setMargins(0, 0, 0, GlassKit.dp(this, 8));
        inner.addView(appList, allp);

        addKeyLabel(inner, "push_title", 13, 0, 0, 6);

        pkgInput = new GlassKit.GlassInput(this, AppI18n.t("pkg_hint"));
        pkgInput.edit.setText(savedPkg);
        pkgInput.setTag("kh:pkg_hint");
        redrawViews.add(pkgInput);
        appsFixMargins(inner, pkgInput, 40, 6);

        LinearLayout apRow = new LinearLayout(this);
        apRow.setOrientation(LinearLayout.HORIZONTAL);
        GlassKit.GlassButton btnPick = btnK("pick_apk", 1, 36, this::pickApk);
        GlassKit.GlassButton btnCancel = btnK("cancel", 0, 36, () -> {
            installCancel = true;
            if (activeServer != null) activeServer.stop();
            installStatusText.setText(AppI18n.t("install_cancelled"));
        });
        apRow.addView(btnPick, lpWeightM(1, 36, 0, 6));
        apRow.addView(btnCancel, lpWeightM(0.35f, 36, 0, 0));
        inner.addView(apRow, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 36), 0, 0, 0, 0, 6));

        LinearLayout urlRow = new LinearLayout(this);
        urlRow.setOrientation(LinearLayout.HORIZONTAL);
        urlInput = new GlassKit.GlassInput(this, AppI18n.t("url_hint"));
        urlInput.edit.setText(savedUrl);
        urlInput.setTag("kh:url_hint");
        redrawViews.add(urlInput);
        GlassKit.GlassButton btnUrl = btnK("url_install", 0, 36, () -> installFromUrl(urlInput.edit.getText().toString().trim()));
        urlRow.addView(urlInput, lpWeightM(1, 36, 0, 8));
        urlRow.addView(btnUrl, new LinearLayout.LayoutParams(GlassKit.dp(this, 88), GlassKit.dp(this, 36)));
        inner.addView(urlRow, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 36), 0, 0, 0, 0, 6));

        installBar = new GlassKit.ProgressLine(this);
        redrawViews.add(installBar);
        inner.addView(installBar, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 6), 0, 0, 0, 0, 4));

        installStatusText = GlassKit.label(this, AppI18n.t("install_status_default"), 10.5f, GlassKit.colDim(), false);
        installStatusText.setMaxLines(2);
        dimLabels.add(installStatusText);
        inner.addView(installStatusText, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 0, 0, 0, 0, 0));

        card.addView(inner, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        redrawViews.add(card);
        return card;
    }

    private void appsFixMargins(LinearLayout parent, View v, int hDp, int bDp) {
        parent.addView(v, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, hDp), 0, 0, 0, 0, bDp));
    }

    private View buildConnCard() {
        GlassKit.GlassCard card = new GlassKit.GlassCard(this);
        LinearLayout inner = new LinearLayout(this);
        inner.setOrientation(LinearLayout.VERTICAL);

        addKeyLabel(inner, "conn_title", 15, 0, 0, 6);

        LinearLayout ipRow = new LinearLayout(this);
        ipRow.setOrientation(LinearLayout.HORIZONTAL);
        ipInput = new GlassKit.GlassInput(this, AppI18n.t("tv_ip"));
        ipInput.edit.setText(savedIp);
        ipInput.setTag("kh:tv_ip");
        portInput = new GlassKit.GlassInput(this, AppI18n.t("port"));
        portInput.edit.setText(savedPort);
        portInput.setTag("kh:port");
        redrawViews.add(ipInput); redrawViews.add(portInput);
        ipRow.addView(ipInput, lpWeightM(1, 36, 0, 6));
        ipRow.addView(portInput, lpWeightM(0.38f, 36, 0, 0));
        inner.addView(ipRow, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 36), 0, 0, 0, 0, 6));

        LinearLayout connBtnRow = new LinearLayout(this);
        connBtnRow.setOrientation(LinearLayout.HORIZONTAL);
        GlassKit.GlassButton btnSearch = btnK("search", 0, 36, this::startDiscover);
        btnConnect = btn(connected ? AppI18n.t("disconnect") : AppI18n.t("connect_tv"), 1, 36, this::toggleConnect);
        btnConnect.setMinimumWidth(0);
        btnSearch.setMinimumWidth(0);
        connBtnRow.addView(btnSearch, lpWeightM(0.7f, 36, 0, 6));
        connBtnRow.addView(btnConnect, lpWeightM(1.15f, 36, 0, 0));
        inner.addView(connBtnRow, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 36), 0, 0, 0, 0, 8));

        LinearLayout macRow = new LinearLayout(this);
        macRow.setOrientation(LinearLayout.HORIZONTAL);
        macInput = new GlassKit.GlassInput(this, AppI18n.t("mac_hint"));
        macInput.edit.setText(savedMac);
        macInput.setTag("kh:mac_hint");
        redrawViews.add(macInput);
        GlassKit.GlassButton btnWake = btnK("wol", 0, 36, this::sendWakeOnLan);
        macRow.addView(macInput, lpWeightM(1, 36, 0, 8));
        macRow.addView(btnWake, new LinearLayout.LayoutParams(GlassKit.dp(this, 64), GlassKit.dp(this, 36)));
        inner.addView(macRow, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 36), 0, 0, 0, 0, 8));

        LinearLayout logHeader = new LinearLayout(this);
        logHeader.setOrientation(LinearLayout.HORIZONTAL);
        logHeader.setGravity(Gravity.CENTER_VERTICAL);
        TextView lTitle = GlassKit.label(this, AppI18n.t("logs_title"), 12, GlassKit.colText(), true);
        lTitle.setTag("k:logs_title");
        bodyLabels.add(lTitle);
        logHeader.addView(lTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        TextView copyTv = makeMiniTextBtnKey("copy", v -> {
            try {
                android.content.ClipboardManager cm = (android.content.ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
                cm.setPrimaryClip(android.content.ClipData.newPlainText("T-Cast Log", logText.getText().toString()));
                toast(AppI18n.t("toast_copied"));
            } catch (Exception ignored) { }
        });
        TextView clearTv = makeMiniTextBtnKey("clear", v -> logText.setText(""));
        logHeader.addView(copyTv, lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, GlassKit.dp(this, 26), 0, 0, 0, 6, 0));
        logHeader.addView(clearTv, lpMargin(ViewGroup.LayoutParams.WRAP_CONTENT, GlassKit.dp(this, 26), 0, 0, 0, 0, 0));
        inner.addView(logHeader, lpMargin(ViewGroup.LayoutParams.MATCH_PARENT, GlassKit.dp(this, 28), 0, 0, 0, 0, 4));

        logScroll = new ScrollView(this);
        logText = new TextView(this);
        logText.setTextSize(10);
        logText.setTextColor(GlassKit.colSub());
        logText.setTypeface(android.graphics.Typeface.MONOSPACE);
        logText.setLineSpacing(2f, 1f);
        subLabels.add(logText);
        logScroll.addView(logText, new ScrollView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        GradientDrawable lbBg = new GradientDrawable();
        lbBg.setColor(GlassKit.dark ? Color.argb(70, 4, 9, 20) : Color.argb(40, 12, 24, 48));
        lbBg.setCornerRadius(GlassKit.dp(this, 12));
        logScroll.setBackground(lbBg);
        logScroll.setPadding(GlassKit.dp(this, 8), GlassKit.dp(this, 6), GlassKit.dp(this, 8), GlassKit.dp(this, 6));
        inner.addView(logScroll, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));

        card.addView(inner, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        redrawViews.add(card);
        return card;
    }

    private TextView makePill(String text) {
        TextView t = new TextView(this);
        t.setText(text);
        t.setTextSize(11);
        t.setTextColor(GlassKit.colText());
        t.setGravity(Gravity.CENTER);
        t.setSingleLine(true);
        t.setPadding(GlassKit.dp(this, 10), 0, GlassKit.dp(this, 10), 0);
        t.setBackground(makePillBg());
        bodyLabels.add(t);
        return t;
    }

    private android.graphics.drawable.GradientDrawable makePillBg() {
        android.graphics.drawable.GradientDrawable gd = new android.graphics.drawable.GradientDrawable();
        gd.setCornerRadius(GlassKit.dp(this, 16));
        gd.setColor(GlassKit.dark ? Color.argb(48, 255, 255, 255) : Color.argb(195, 255, 255, 255));
        gd.setStroke(1, GlassKit.dark ? Color.argb(80, 255, 255, 255) : Color.argb(120, 170, 195, 230));
        return gd;
    }

    private TextView makeMiniTextBtnKey(String key, View.OnClickListener l) {
        TextView t = new TextView(this);
        t.setText(AppI18n.t(key));
        t.setTag("k:" + key);
        t.setTextSize(11);
        t.setTextColor(GlassKit.colSub());
        t.setGravity(Gravity.CENTER);
        t.setPadding(GlassKit.dp(this, 10), 0, GlassKit.dp(this, 10), 0);
        t.setBackground(makePillBg());
        t.setOnClickListener(l);
        subLabels.add(t);
        return t;
    }

    private void updateStatusWidgets() {
        if (statusPill != null) {
            statusPill.setText(connected ? (AppI18n.t("status_connected") + (currentHost.isEmpty() ? "" : " · " + currentHost))
                    : (connecting ? AppI18n.t("status_connecting") : AppI18n.t("status_disconnected")));
        }
        if (shapePill != null) {
            shapePill.setText(formLabelText());
        }
        if (btnConnect != null) {
            btnConnect.text = connected ? AppI18n.t("disconnect") : (connecting ? AppI18n.t("status_connecting") : AppI18n.t("connect_tv"));
            btnConnect.invalidate();
        }
        if (btnMode != null) {
            btnMode.text = modeTitleText();
            btnMode.invalidate();
        }
        refreshFormSummaryTexts(rootFrame);
    }

    private void applyThemeToUi() {
        for (TextView t : bodyLabels) t.setTextColor(GlassKit.colText());
        for (TextView t : subLabels) t.setTextColor(GlassKit.colSub());
        for (TextView t : dimLabels) t.setTextColor(GlassKit.colDim());
        for (View v : redrawViews) v.invalidate();
        if (statusPill != null) statusPill.setBackground(makePillBg());
        if (shapePill != null) shapePill.setBackground(makePillBg());
        if (auroraBg != null) {
            int[] loc = new int[2];
            auroraBg.getLocationInWindow(loc);
            GlassKit.bgWindowX = loc[0];
            GlassKit.bgWindowY = loc[1];
            auroraBg.regenerate(auroraBg.getWidth(), auroraBg.getHeight());
            auroraBg.invalidate();
        }
        if (rootFrame != null) rootFrame.invalidate();
    }

    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        if (auroraBg != null) {
            auroraBg.post(() -> auroraBg.regenerate(auroraBg.getWidth(), auroraBg.getHeight()));
        }
        if (gateKind == GK_ALLOWED && currentLayoutBucket() != mainLayoutBucket) {
            rebuildMainPage();
        }
        evaluateGate();
    }

    @Override
    protected void onDestroy() {
        destroyed = true;
        stopUnfoldAnim();
        stopSplashAnim();
        mainHandler.removeCallbacks(gateTickRunnable);
        mainHandler.removeCallbacks(keepAliveTask);
        if (foldMonitor != null) foldMonitor.stop();
        if (activeServer != null) activeServer.stop();
        try { client.close(); } catch (Exception ignored) { }
        if (worker != null) worker.shutdownNow();
        super.onDestroy();
    }

    // ---------------- Networking actions ----------------
    private void cycleMode() {
        modeIdx = (modeIdx + 1) % modes.length;
        if (btnMode != null) {
            btnMode.text = modeTitleText();
            btnMode.invalidate();
        }
        toast(modeTitleText());
    }

    private void sendKey(String key) {
        if (!ensureConnected()) return;
        worker.execute(() -> {
            try { client.sendKey(key); } catch (Exception e) { handleNetError("按键失败", e); }
        });
    }

    private void sendKeyFast(String key) {
        if (!ensureConnected()) return;
        worker.execute(() -> {
            try { client.sendKeyFast(key); } catch (Exception e) { handleNetError("按键发送失败", e); }
        });
    }

    private boolean ensureConnected() {
        if (!connected || !client.isConnected()) {
            toast(AppI18n.t("toast_connect_first"));
            return false;
        }
        return true;
    }

    private void toggleConnect() {
        if (connected) {
            connected = false;
            worker.execute(() -> {
                client.close();
                mainHandler.post(() -> updateConnUi(false, ""));
            });
            log("已主动断开连接");
            return;
        }
        if (connecting) { toast(AppI18n.t("status_connecting")); return; }
        String host = ipInput.edit.getText().toString().trim();
        int port = 6553;
        try { port = Integer.parseInt(portInput.edit.getText().toString().trim()); } catch (Exception ignored) { }
        if (host.length() == 0) { toast(AppI18n.t("toast_input_ip")); return; }
        final int fport = port;
        connecting = true;
        btnConnect.text = AppI18n.t("status_connecting");
        btnConnect.invalidate();
        statusPill.setText(AppI18n.t("status_connecting"));
        final String mode = modes[modeIdx];
        log("正在连接 " + host + ":" + port + "（模式: " + modeLabels[modeIdx] + "）…");
        worker.execute(() -> {
            try {
                String androidId = Settings.Secure.getString(getContentResolver(), Settings.Secure.ANDROID_ID);
                client.connect(host, fport, mode, androidId);
                // Verify with heartbeat/ping so false connect isn't claimed
                try { client.ping(); } catch (Exception ignored) { }
                boolean ok = client.isConnected();
                connected = ok;
                currentHost = host;
                mainHandler.post(() -> {
                    connecting = false;
                    btnConnect.text = ok ? AppI18n.t("disconnect") : AppI18n.t("connect_tv");
                    btnConnect.invalidate();
                    updateConnUi(ok, host);
                    if (ok) {
                        String info = client.tvType.length() > 0 ? ("型号类别 " + client.tvType) : "";
                        log("✓ 已连接 " + host + "（加密通道: " + (client.encrypted ? "AES" : "明文") + "） " + info);
                    } else {
                        log("连接失败：电视未建立会话");
                    }
                });
            } catch (Exception e) {
                connected = false;
                mainHandler.post(() -> {
                    connecting = false;
                    btnConnect.text = AppI18n.t("connect_tv");
                    btnConnect.invalidate();
                    updateConnUi(false, "");
                });
                log("连接出错：" + e.getMessage());
            }
        });
    }

    private void updateConnUi(boolean ok, String host) {
        connected = ok;
        statusPill.setText(ok ? (AppI18n.t("status_connected") + " · " + host) : AppI18n.t("status_disconnected"));
        btnConnect.text = ok ? AppI18n.t("disconnect") : AppI18n.t("connect_tv");
        btnConnect.invalidate();
    }

    private void handleNetError(String what, Exception e) {
        String msg = e.getMessage();
        log(what + "：" + (msg != null ? msg : e.getClass().getSimpleName()));
        if (!client.isConnected()) {
            connected = false;
            mainHandler.post(() -> updateConnUi(false, ""));
        }
    }

    private void startDiscover() {
        log("正在局域网广播搜索电视（UDP 6537）…");
        toast("正在搜索局域网内的电视…");
        WifiManager.MulticastLock ml = null;
        TCastProtocol.MulticastLockHolder holder = null;
        try {
            WifiManager wm = (WifiManager) getApplicationContext().getSystemService(Context.WIFI_SERVICE);
            if (wm != null) {
                ml = wm.createMulticastLock("tcast_discover");
                ml.setReferenceCounted(true);
                ml.acquire();
                try {
                    java.lang.reflect.Method rel = ml.getClass().getMethod("release");
                    holder = new TCastProtocol.MulticastLockHolder(ml, rel);
                } catch (Exception ignored) { }
            }
        } catch (Exception ignored) { }
        final TCastProtocol.MulticastLockHolder fholder = holder;

        worker.execute(() -> {
            List<TCastProtocol.DiscoveredDevice> found = TCastProtocol.discover("T-Cast-Pad", 4.0, null, fholder);
            mainHandler.post(() -> {
                if (found.isEmpty()) {
                    log("未自动搜到电视（部分网络隔离 AP/广播），可手动输入电视 IP 直连。");
                    toast(AppI18n.t("toast_input_ip"));
                    return;
                }
                log("发现 " + found.size() + " 台电视设备");
                if (found.size() == 1) {
                    TCastProtocol.DiscoveredDevice d = found.get(0);
                    ipInput.edit.setText(d.ip);
                    if (d.mac.length() > 0 && d.mac.length() <= 20) macInput.edit.setText(d.mac);
                    log("已填入电视：" + d.name + "（" + d.ip + "），点「连接电视」即可连接");
                    toast("已找到电视 " + d.ip + "，已填入 IP");
                } else {
                    String[] items = new String[found.size()];
                    for (int i = 0; i < found.size(); i++) items[i] = found.get(i).name + "  (" + found.get(i).ip + ")";
                    new AlertDialog.Builder(this)
                            .setTitle(AppI18n.t("pick_tv_title"))
                            .setItems(items, (dialog, which) -> {
                                TCastProtocol.DiscoveredDevice d = found.get(which);
                                ipInput.edit.setText(d.ip);
                                if (d.mac.length() > 0 && d.mac.length() <= 20) macInput.edit.setText(d.mac);
                                log("已选择 " + d.name + "（" + d.ip + "）");
                            })
                            .setNegativeButton(AppI18n.t("close"), null)
                            .show();
                }
            });
        });
    }

    private void refreshApps() {
        if (!ensureConnected()) return;
        log("正在请求电视应用列表 (223>>GET)…");
        worker.execute(() -> {
            try {
                List<String> raw = client.listAppsRaw();
                List<String> pkgs = TCastProtocol.extractPackages(raw);
                mainHandler.post(() -> {
                    appList.packages.clear();
                    appList.packages.addAll(pkgs);
                    appList.invalidate();
                    log("识别出 " + pkgs.size() + " 个应用包名");
                    if (pkgs.isEmpty() && !raw.isEmpty()) {
                        String joined = raw.get(0);
                        log("电视原始回执（节选）: " + (joined.length() > 140 ? joined.substring(0, 140) + "…" : joined));
                    }
                });
            } catch (Exception e) { handleNetError("获取应用列表失败", e); }
        });
    }

    private void launchApp(String pkg) {
        if (!ensureConnected()) return;
        worker.execute(() -> {
            try {
                client.launch(pkg);
                log("已发送启动指令：" + pkg);
            } catch (Exception e) { handleNetError("启动应用失败", e); }
        });
    }

    private void sendWakeOnLan() {
        String mac = macInput.edit.getText().toString().trim();
        if (mac.length() < 12) { toast(AppI18n.t("toast_input_mac")); return; }
        log("正在向局域网发送 WOL 魔术包（UDP 7778 ×5 + 端口 9）…");
        worker.execute(() -> {
            try {
                for (InetAddress ba : TCastProtocol.getBroadcastAddrs()) {
                    try { TCastProtocol.sendWol(mac, ba); } catch (Exception ignored) { }
                }
                mainHandler.post(() -> toast("唤醒包已发出，冷启动约 20~60 秒上线"));
            } catch (Exception e) {
                mainHandler.post(() -> toast("WOL 发送失败：" + e.getMessage()));
            }
        });
    }

    // ---------------- APK install ----------------
    private void pickApk() {
        if (!ensureConnected()) return;
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        intent.addCategory(Intent.CATEGORY_OPENABLE);
        intent.setType("*/*");
        intent.putExtra(Intent.EXTRA_MIME_TYPES, new String[]{"application/vnd.android.package-archive", "application/octet-stream"});
        startActivityForResult(Intent.createChooser(intent, "选择要安装到电视的 APK"), REQ_PICK_APK);
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQ_PICK_APK && resultCode == RESULT_OK && data != null && data.getData() != null) {
            Uri uri = data.getData();
            pkgInput.edit.setText("正在解析 APK…");
            installStatusText.setText(AppI18n.t("install_prep_local"));
            worker.execute(() -> {
                File tmp = null;
                try {
                    String name = queryDisplayName(uri);
                    if (!name.toLowerCase(Locale.US).endsWith(".apk")) name = name + ".apk";
                    tmp = new File(getCacheDir(), "push_" + System.currentTimeMillis() + ".apk");
                    InputStream in = getContentResolver().openInputStream(uri);
                    if (in == null) throw new Exception("无法读取所选文件");
                    FileOutputStream fos = new FileOutputStream(tmp);
                    byte[] buf = new byte[65536];
                    int n;
                    while ((n = in.read(buf)) > 0) fos.write(buf, 0, n);
                    fos.close();
                    in.close();

                    String realPkg = pkgInput.edit.getText().toString().trim();
                    String label = name.replaceAll("(?i)\\.apk$", "");
                    String ver = "1";
                    PackageManager pm = getPackageManager();
                    PackageInfo pi = pm.getPackageArchiveInfo(tmp.getAbsolutePath(), 0);
                    if (pi != null) {
                        if (pi.packageName != null && pi.packageName.length() > 0) realPkg = pi.packageName;
                        ver = String.valueOf(pi.versionCode);
                        if (pi.applicationInfo != null) {
                            CharSequence cs = pi.applicationInfo.loadLabel(pm);
                            if (cs != null && cs.length() > 0) label = cs.toString();
                        }
                    }
                    if (realPkg.startsWith("正在解析") || realPkg.length() == 0) {
                        throw new Exception("未能识别包名，请在包名输入框手动填写后再推送");
                    }
                    final String fPkg = realPkg, fLabel = label, fVer = ver;
                    final File fTmp = tmp;
                    final String cleanName = name;
                    mainHandler.post(() -> {
                        pkgInput.edit.setText(fPkg);
                        installBar.progress = 0f;
                        installBar.invalidate();
                    });
                    pushLocalApk(fTmp, cleanName, fPkg, fLabel, fVer);
                } catch (Exception e) {
                    mainHandler.post(() -> {
                        installStatusText.setText("APK 读取失败");
                        pkgInput.edit.setText("");
                    });
                    log("读取 APK 失败：" + e.getMessage());
                    if (tmp != null) tmp.delete();
                }
            });
        }
    }

    private String queryDisplayName(Uri uri) {
        String res = "app.apk";
        try (android.database.Cursor c = getContentResolver().query(uri, new String[]{android.provider.OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (c != null && c.moveToFirst()) {
                int idx = c.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME);
                if (idx >= 0) {
                    String s = c.getString(idx);
                    if (s != null && s.length() > 0) res = s;
                }
            }
        } catch (Exception ignored) { }
        return res;
    }

    private void pushLocalApk(File file, String fileName, String pkg, String label, String ver) {
        if (!ensureConnected()) { file.delete(); return; }
        installCancel = false;
        worker.execute(() -> {
            LocalApkServer server = null;
            try {
                server = new LocalApkServer(file, fileName);
                activeServer = server;
                String url = server.start();
                String sizeMb = String.valueOf(Math.max(1, Math.round(file.length() / 1048576.0f)));
                log("局域网临时分发已启动（电视直连拉取）");
                log("推送包：" + label + " (" + pkg + ") " + sizeMb + "MB");
                installStatusText.setText("正在通知电视下载安装包…");
                client.sendInstallRequest(url, pkg, label, ver, sizeMb);

                long deadline = System.currentTimeMillis() + 300000;
                boolean finished = false;
                String lastMsg = "正在通知电视下载安装包…";
                while (System.currentTimeMillis() < deadline && !installCancel) {
                    List<String> msgs = client.readAvailable(1.2, null);
                    boolean gotProgress = false;
                    for (String m : msgs) {
                        String st = TCastProtocol.parseInstallStatus(m, pkg);
                        if (st == null) continue;
                        String[] kv = st.split("\\|", 2);
                        String kind = kv[0], code = kv.length > 1 ? kv[1] : "";
                        if ("INSTALL".equals(kind) && code.toLowerCase(Locale.US).contains("denied")) {
                            finished = true;
                            lastMsg = "电视拒绝安装（该应用被电视拦截）";
                            log("✗ " + lastMsg);
                            break;
                        }
                        if (!"PROGRESS".equals(kind)) continue;
                        gotProgress = true;
                        String[] cc = code.split(":", 2);
                        String stage = cc[0];
                        if ("1".equals(stage)) {
                            int pct = -1;
                            if (cc.length > 1) {
                                try { pct = (int) Float.parseFloat(cc[1]); } catch (Exception ignored) { }
                            }
                            if (pct >= 0) {
                                float fp = pct / 100f;
                                lastMsg = "电视正在下载安装包… " + pct + "%";
                                mainHandler.post(() -> { installBar.progress = Math.min(1f, fp); installBar.invalidate(); });
                            } else {
                                lastMsg = "电视正在下载安装包…";
                            }
                        } else if ("3".equals(stage)) {
                            lastMsg = AppI18n.t("install_tv_installing");
                            mainHandler.post(() -> { installBar.progress = 1f; installBar.invalidate(); });
                        } else if ("5".equals(stage)) {
                            lastMsg = AppI18n.t("install_ok");
                            mainHandler.post(() -> { installBar.progress = 1f; installBar.invalidate(); });
                            finished = true;
                            log("✓ " + label + " 安装完成");
                            break;
                        } else if ("2".equals(stage) || "4".equals(stage)) {
                            lastMsg = "✗ 安装失败（电视返回状态 " + code + "）";
                            finished = true;
                            log(lastMsg);
                            break;
                        } else if (code.contains("confirm")) {
                            lastMsg = AppI18n.t("install_wait_confirm");
                        }
                    }
                    if (finished) break;
                    final String lm = lastMsg;
                    mainHandler.post(() -> installStatusText.setText(lm));
                    if (installCancel) {
                        mainHandler.post(() -> installStatusText.setText("安装已取消"));
                        log("用户取消了安装任务");
                        break;
                    }
                }
                if (!finished && !installCancel) {
                    log("安装流程超时结束");
                    mainHandler.post(() -> installStatusText.setText("安装等待超时，请检查电视弹窗状态"));
                } else {
                    final String endMsg = lastMsg;
                    mainHandler.post(() -> { if (!installCancel) installStatusText.setText(endMsg); });
                }
            } catch (Exception e) {
                log("推送安装出错：" + e.getMessage());
                mainHandler.post(() -> installStatusText.setText("推送失败：" + e.getMessage()));
            } finally {
                if (server != null) server.stop();
                activeServer = null;
                try { file.delete(); } catch (Exception ignored) { }
            }
        });
    }

    private void installFromUrl(String url) {
        if (!ensureConnected()) return;
        if (url.length() == 0 || (!url.startsWith("http://") && !url.startsWith("https://"))) {
            toast(AppI18n.t("install_bad_url"));
            return;
        }
        String pkg = pkgInput.edit.getText().toString().trim();
        if (pkg.length() == 0 || pkg.startsWith("正在")) {
            toast(AppI18n.t("toast_fill_pkg"));
            return;
        }
        installCancel = false;
        installBar.progress = 0.1f;
        installBar.invalidate();
        installStatusText.setText(AppI18n.t("install_sending_url"));
        log("URL 安装 → " + pkg);
        worker.execute(() -> {
            try {
                client.sendInstallRequest(url, pkg, "App", "1", "10");
                long deadline = System.currentTimeMillis() + 240000;
                boolean done = false;
                while (System.currentTimeMillis() < deadline && !installCancel) {
                    List<String> msgs = client.readAvailable(1.5, null);
                    for (String m : msgs) {
                        String st = TCastProtocol.parseInstallStatus(m, pkg);
                        if (st == null) continue;
                        String[] kv = st.split("\\|", 2);
                        String kind = kv[0], code = kv.length > 1 ? kv[1] : "";
                        if ("PROGRESS".equals(kind)) {
                            String[] cc = code.split(":", 2);
                            if ("1".equals(cc[0])) {
                                final int pct = cc.length > 1 ? safeInt(cc[1]) : -1;
                                mainHandler.post(() -> {
                                    if (pct >= 0) { installBar.progress = Math.min(1f, pct / 100f); installBar.invalidate(); installStatusText.setText(AppI18n.tf("install_dl_pct", String.valueOf(pct))); }
                                });
                            } else if ("3".equals(cc[0])) {
                                mainHandler.post(() -> { installBar.progress = 1f; installBar.invalidate(); installStatusText.setText(AppI18n.t("install_tv_installing")); });
                            } else if ("5".equals(cc[0])) {
                                done = true;
                                mainHandler.post(() -> { installBar.progress = 1f; installBar.invalidate(); installStatusText.setText(AppI18n.t("install_ok")); });
                                log("✓ 安装完成");
                                break;
                            } else if ("2".equals(cc[0]) || "4".equals(cc[0])) {
                                done = true;
                                mainHandler.post(() -> installStatusText.setText("✗ 安装失败（状态 " + code + "）"));
                                log("✗ URL 安装失败：" + code);
                                break;
                            }
                        }
                    }
                    if (done) break;
                }
            } catch (Exception e) { handleNetError("URL 安装失败", e); }
        });
    }

    private static int safeInt(String s) {
        try { return (int) Float.parseFloat(s.trim()); } catch (Exception e) { return -1; }
    }

    private void log(String line) {
        mainHandler.post(() -> {
            if (logText == null) return;
            String ts = new SimpleDateFormat("HH:mm:ss", Locale.US).format(new Date());
            String cur = logText.getText().toString();
            String next = cur.length() == 0 ? ("[" + ts + "] " + line) : (cur + "\n[" + ts + "] " + line);
            // keep last ~400 lines
            int lines = 0, cut = 0;
            for (int i = next.length() - 1; i >= 0; i--) {
                if (next.charAt(i) == '\n') { lines++; if (lines > 350) { cut = i + 1; break; } }
            }
            if (cut > 0) next = next.substring(cut);
            logText.setText(next);
            logScroll.post(() -> logScroll.fullScroll(View.FOCUS_DOWN));
        });
    }

    private void toast(String msg) {
        android.widget.Toast.makeText(this, msg, android.widget.Toast.LENGTH_SHORT).show();
    }

    private void hideKeyboard() {
        try {
            InputMethodManager imm = (InputMethodManager) getSystemService(Context.INPUT_METHOD_SERVICE);
            if (imm != null && getCurrentFocus() != null) imm.hideSoftInputFromWindow(getCurrentFocus().getWindowToken(), 0);
        } catch (Exception ignored) { }
    }
}
