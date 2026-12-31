package com.yufenglab.tcast;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.Outline;
import android.graphics.RenderEffect;
import android.graphics.BlurMaskFilter;
import android.view.ViewOutlineProvider;
import android.os.Build;
import android.graphics.RadialGradient;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Shader;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;

public final class GlassKit {
    private GlassKit() {}

    public static boolean dark = true;
    public static Bitmap bgBitmap = null;
    public static Bitmap bgBitmapSoft = null;
    public static int bgWindowX = 0, bgWindowY = 0;
    public static boolean nativeBlurEnabled = true;
    public static String strEmpty = "连接电视后点「刷新应用」获取列表";
    public static String strLaunch = "启动";

    public static final int ACCENT_BLUE = Color.rgb(10, 132, 255);
    public static final int ACCENT_CYAN = Color.rgb(100, 210, 255);

    public static int dp(Context c, float v) {
        return (int) (v * c.getResources().getDisplayMetrics().density + 0.5f);
    }

    public static int colText() { return dark ? Color.rgb(244, 248, 255) : Color.rgb(22, 30, 46); }
    public static int colSub() { return dark ? Color.rgb(176, 190, 214) : Color.rgb(78, 92, 116); }
    public static int colDim() { return dark ? Color.rgb(132, 148, 176) : Color.rgb(112, 126, 150); }

    /** Generate soft multi-orb aurora background bitmap using pure shader gradients (GPU-safe, no BlurMaskFilter). */
    public static Bitmap buildAurora(Context ctx, int w, int h) {
        if (w <= 0 || h <= 0) return null;
        Bitmap bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(bmp);
        Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);

        int top = dark ? Color.rgb(11, 18, 36) : Color.rgb(232, 241, 253);
        int bot = dark ? Color.rgb(20, 30, 56) : Color.rgb(245, 249, 255);
        p.setShader(new LinearGradient(0, 0, w * 0.4f, h, top, bot, Shader.TileMode.CLAMP));
        c.drawRect(0, 0, w, h, p);
        p.setShader(null);

        float base = Math.max(w, h);
        float[][] orbs = {
                {0.86f, 0.14f, 0.46f, Color.rgb(30, 136, 255), dark ? 170 : 115},
                {0.12f, 0.88f, 0.42f, Color.rgb(0, 199, 177), dark ? 120 : 80},
                {0.52f, 0.42f, 0.36f, Color.rgb(123, 92, 255), dark ? 125 : 80},
                {0.92f, 0.90f, 0.34f, Color.rgb(255, 107, 157), dark ? 90 : 65},
                {0.25f, 0.12f, 0.30f, Color.rgb(64, 190, 255), dark ? 95 : 70},
        };
        int[] orbColors = {
                Color.rgb(30, 136, 255), Color.rgb(0, 199, 177), Color.rgb(123, 92, 255),
                Color.rgb(255, 107, 157), Color.rgb(64, 190, 255)
        };
        int[] orbAlphas = dark ? new int[]{170, 120, 125, 90, 95} : new int[]{115, 80, 80, 65, 70};
        for (int i = 0; i < orbs.length; i++) {
            float[] o = orbs[i];
            int raw = orbColors[i];
            int cc = Color.argb(orbAlphas[i], Color.red(raw), Color.green(raw), Color.blue(raw));
            p.setShader(new RadialGradient(w * o[0], h * o[1], base * o[2],
                    new int[]{cc, Color.argb(0, Color.red(raw), Color.green(raw), Color.blue(raw))},
                    new float[]{0f, 1f}, Shader.TileMode.CLAMP));
            c.drawRect(0, 0, w, h, p);
            p.setShader(null);
        }

        // Low-res pre-blurred fallback backdrop for API 26..30 (smooth bilinear upscale, no CPU blur cost)
        int sw = Math.max(16, w / 6), sh = Math.max(16, h / 6);
        Bitmap small = Bitmap.createBitmap(sw, sh, Bitmap.Config.ARGB_8888);
        Canvas sc = new Canvas(small);
        Paint sp = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
        sc.drawBitmap(bmp, new Rect(0, 0, w, h), new RectF(0, 0, sw, sh), sp);
        // second tiny pass further softens detail
        Bitmap tiny = Bitmap.createBitmap(Math.max(8, sw / 2), Math.max(8, sh / 2), Bitmap.Config.ARGB_8888);
        new Canvas(tiny).drawBitmap(small, null, new RectF(0, 0, tiny.getWidth(), tiny.getHeight()), sp);
        sc.drawBitmap(tiny, null, new RectF(0, 0, sw, sh), sp);
        tiny.recycle();
        bgBitmapSoft = small;
        return bmp;
    }

    public static Path roundRectPath(RectF r, float radius) {
        Path p = new Path();
        p.addRoundRect(r, radius, radius, Path.Direction.CW);
        return p;
    }

    /** Draw glass body (sampling background behind it) into given canvas area. */
    public static void drawGlassSurface(Canvas canvas, RectF rect, float radius, View self, boolean subtle) {
        canvas.save();
        Path clip = roundRectPath(rect, radius);
        canvas.clipPath(clip);

        // Sample underlying aurora bitmap if available
        Bitmap bg = bgBitmap;
        if (bg != null && !bg.isRecycled() && self != null) {
            int[] loc = new int[2];
            self.getLocationInWindow(loc);
            float left = loc[0] - bgWindowX + rect.left;
            float top = loc[1] - bgWindowY + rect.top;
            Rect src = new Rect((int) left, (int) top, (int) (left + rect.width()), (int) (top + rect.height()));
            src.left = Math.max(0, Math.min(bg.getWidth() - 1, src.left));
            src.top = Math.max(0, Math.min(bg.getHeight() - 1, src.top));
            src.right = Math.max(src.left + 1, Math.min(bg.getWidth(), src.right));
            src.bottom = Math.max(src.top + 1, Math.min(bg.getHeight(), src.bottom));
            Paint sampleP = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
            canvas.drawBitmap(bg, src, new RectF(rect.left, rect.top, rect.right, rect.bottom), sampleP);
        } else {
            canvas.drawColor(dark ? Color.rgb(20, 30, 52) : Color.rgb(235, 243, 255));
        }

        Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
        int overlay = dark ? (subtle ? Color.argb(105, 24, 34, 58) : Color.argb(138, 26, 36, 62))
                           : (subtle ? Color.argb(135, 255, 255, 255) : Color.argb(168, 255, 255, 255));
        fill.setColor(overlay);
        canvas.drawRoundRect(rect, radius, radius, fill);

        // Top inner sheen gradient (liquid glass feel)
        Paint sheen = new Paint(Paint.ANTI_ALIAS_FLAG);
        sheen.setShader(new LinearGradient(0, rect.top, 0, rect.bottom,
                dark ? Color.argb(34, 255, 255, 255) : Color.argb(90, 255, 255, 255),
                Color.TRANSPARENT, Shader.TileMode.CLAMP));
        sheen.setStyle(Paint.Style.FILL);
        canvas.drawRoundRect(rect, radius, radius, sheen);

        canvas.restore();

        // Specular border: bright on top-left, softer on bottom-right
        Paint stroke = new Paint(Paint.ANTI_ALIAS_FLAG);
        stroke.setStyle(Paint.Style.STROKE);
        stroke.setStrokeWidth(Math.max(2f, rect.width() * 0.0006f + 2f));
        stroke.setShader(new LinearGradient(rect.left, rect.top, rect.right, rect.bottom,
                dark ? Color.argb(115, 255, 255, 255) : Color.argb(220, 255, 255, 255),
                dark ? Color.argb(38, 255, 255, 255) : Color.argb(160, 205, 220, 245),
                Shader.TileMode.CLAMP));
        canvas.drawRoundRect(new RectF(rect.left + 1, rect.top + 1, rect.right - 1, rect.bottom - 1), radius - 1, radius - 1, stroke);
    }

    /** Draws the backdrop sample inside a card; blurred natively by RenderEffect on Android 12+. */
    private static class BackdropLayer extends View {
        private final float radiusDp;
        private final boolean subtle;
        public BackdropLayer(Context ctx, float radiusDp, boolean subtle) {
            super(ctx);
            this.radiusDp = radiusDp;
            this.subtle = subtle;
            setClickable(false);
            setWillNotDraw(false);
            setOutlineProvider(new ViewOutlineProvider() {
                @Override
                public void getOutline(View view, Outline outline) {
                    float r = dp(view.getContext(), radiusDp);
                    outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), r);
                }
            });
            setClipToOutline(true);
            if (Build.VERSION.SDK_INT >= 31 && nativeBlurEnabled) {
                Api31Blur.apply(this);
            }
        }

        @Override
        protected void onDraw(Canvas canvas) {
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);

            // Overscan by blur radius so RenderEffect never samples transparent edges at card borders
            float pad = dp(getContext(), 24);
            Bitmap bg = bgBitmap;
            if (bg != null && !bg.isRecycled() && Build.VERSION.SDK_INT >= 31 && nativeBlurEnabled) {
                int[] loc = new int[2];
                getLocationInWindow(loc);
                float sx = (loc[0] - bgWindowX - pad) * bg.getWidth() / Math.max(1f, getRootView().getWidth());
                float sy = (loc[1] - bgWindowY - pad) * bg.getHeight() / Math.max(1f, getRootView().getHeight());
                float rw = (w + pad * 2) * bg.getWidth() / Math.max(1f, getRootView().getWidth());
                float rh = (h + pad * 2) * bg.getHeight() / Math.max(1f, getRootView().getHeight());
                int l = Math.max(0, Math.min(bg.getWidth() - 2, (int) sx));
                int t = Math.max(0, Math.min(bg.getHeight() - 2, (int) sy));
                int r = Math.max(l + 1, Math.min(bg.getWidth(), (int) (sx + rw)));
                int b = Math.max(t + 1, Math.min(bg.getHeight(), (int) (sy + rh)));
                canvas.drawBitmap(bg, new Rect(l, t, r, b), new RectF(-pad, -pad, w + pad, h + pad), p);
            } else {
                Bitmap soft = bgBitmapSoft != null ? bgBitmapSoft : bg;
                if (soft != null && !soft.isRecycled()) {
                    int[] loc = new int[2];
                    getLocationInWindow(loc);
                    float rootW = Math.max(1f, getRootView().getWidth());
                    float rootH = Math.max(1f, getRootView().getHeight());
                    float l = Math.max(0, (loc[0] - bgWindowX) / rootW * soft.getWidth());
                    float t = Math.max(0, (loc[1] - bgWindowY) / rootH * soft.getHeight());
                    float r = Math.min(soft.getWidth(), (loc[0] - bgWindowX + w) / rootW * soft.getWidth());
                    float b = Math.min(soft.getHeight(), (loc[1] - bgWindowY + h) / rootH * soft.getHeight());
                    if (r > l + 1 && b > t + 1) {
                        canvas.drawBitmap(soft, new Rect((int) l, (int) t, (int) r, (int) b), new RectF(0, 0, w, h), p);
                    } else {
                        canvas.drawColor(dark ? Color.rgb(20, 30, 52) : Color.rgb(235, 243, 255));
                    }
                } else {
                    canvas.drawColor(dark ? Color.rgb(20, 30, 52) : Color.rgb(235, 243, 255));
                }
            }

            // Tint scrim above blurred backdrop (liquid glass refraction body)
            int topA = dark ? (subtle ? 92 : 74) : (subtle ? 176 : 156);
            int botA = dark ? (subtle ? 128 : 112) : (subtle ? 215 : 196);
            Paint scrim = new Paint(Paint.ANTI_ALIAS_FLAG);
            scrim.setShader(new LinearGradient(0, 0, 0, h,
                    dark ? Color.argb(topA, 28, 40, 68) : Color.argb(topA, 255, 255, 255),
                    dark ? Color.argb(botA, 14, 22, 40) : Color.argb(botA, 246, 250, 255),
                    Shader.TileMode.CLAMP));
            canvas.drawRect(0, 0, w, h, scrim);

            // Top specular inner glow band (gives liquid surface depth)
            Paint glow = new Paint(Paint.ANTI_ALIAS_FLAG);
            glow.setShader(new LinearGradient(0, 0, 0, Math.min(h, dp(getContext(), 90)),
                    dark ? Color.argb(30, 255, 255, 255) : Color.argb(130, 255, 255, 255),
                    Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawRect(0, 0, w, Math.min(h, dp(getContext(), 90)), glow);
        }
    }

    /** Isolates API 31 RenderEffect / View.setRenderEffect so API 26 class verification never touches them. */
    private static final class Api31Blur {
        static void apply(View v) {
            RenderEffect re = RenderEffect.createBlurEffect(22f, 22f, Shader.TileMode.CLAMP);
            v.setRenderEffect(re);
        }
    }

    /** Frosted liquid-glass container card with native GPU backdrop blur and crisp specular rim. */
    public static class GlassCard extends FrameLayout {
        public float radiusDp = 26f;
        public boolean subtle = false;
        private BackdropLayer backdrop;

        public GlassCard(Context context) {
            super(context);
            setWillNotDraw(false);
            setBackgroundColor(Color.TRANSPARENT);
            int p = dp(context, 18);
            setPadding(p, p, p, p);
            setOutlineProvider(new ViewOutlineProvider() {
                @Override
                public void getOutline(View view, Outline outline) {
                    outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(view.getContext(), radiusDp));
                }
            });
            setElevation(dp(context, 6));
            rebuildBackdrop();
        }

        public void setSubtle(boolean v) {
            subtle = v;
            rebuildBackdrop();
            invalidate();
        }

        private void rebuildBackdrop() {
            if (backdrop != null) removeView(backdrop);
            backdrop = new BackdropLayer(getContext(), radiusDp, subtle);
            addView(backdrop, 0, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        }

        public void refreshBlur() {
            if (backdrop != null) backdrop.invalidate();
        }

        @Override
        protected void dispatchDraw(Canvas canvas) {
            super.dispatchDraw(canvas);
            // Crisp specular rim drawn AFTER blurred layer & content
            float inset = dp(getContext(), 0.6f);
            RectF r = new RectF(inset, inset, getWidth() - inset, getHeight() - inset);
            float rad = Math.max(1f, dp(getContext(), radiusDp) - inset);
            Paint stroke = new Paint(Paint.ANTI_ALIAS_FLAG);
            stroke.setStyle(Paint.Style.STROKE);
            stroke.setStrokeWidth(Math.max(1.5f, dp(getContext(), 1)));
            stroke.setShader(new LinearGradient(r.left, r.top, r.right, r.bottom,
                    dark ? Color.argb(125, 255, 255, 255) : Color.argb(235, 255, 255, 255),
                    dark ? Color.argb(32, 255, 255, 255) : Color.argb(150, 196, 212, 240),
                    Shader.TileMode.CLAMP));
            canvas.drawRoundRect(r, rad, rad, stroke);
        }
    }

    /** Liquid glass capsule button with optional line icon. */
    public static class GlassButton extends View {
        public String text;
        public int kind = 0; // 0 normal glass, 1 accent blue, 2 danger red-tint, 3 subtle ghost
        public String icon = "";
        public int textSizeSp = 13;
        private boolean pressed;
        private OnClickListener clickCb;
        private final Paint tp = new Paint(Paint.ANTI_ALIAS_FLAG);

        public GlassButton(Context context, String text, int kind) {
            super(context);
            this.text = text;
            this.kind = kind;
            setClickable(true);
            setFocusable(true);
        }

        public void setClickCallback(OnClickListener l) { this.clickCb = l; }

        @Override
        public boolean onTouchEvent(MotionEvent event) {
            int a = event.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) {
                pressed = true;
                animate().cancel();
                animate().scaleX(0.955f).scaleY(0.955f).setDuration(110).start();
                invalidate();
                return true;
            } else if (a == MotionEvent.ACTION_UP) {
                boolean was = pressed;
                pressed = false;
                animate().cancel();
                animate().scaleX(1f).scaleY(1f).setDuration(220).start();
                invalidate();
                if (was && isEnabled()) {
                    performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
                    if (clickCb != null) clickCb.onClick(this);
                    else performClick();
                }
                return true;
            } else if (a == MotionEvent.ACTION_CANCEL) {
                pressed = false;
                animate().cancel();
                animate().scaleX(1f).scaleY(1f).setDuration(200).start();
                invalidate();
                return true;
            }
            return super.onTouchEvent(event);
        }

        @Override
        public boolean performClick() {
            super.performClick();
            if (clickCb != null) clickCb.onClick(this);
            return true;
        }

        @Override
        protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
            tp.setTextSize(getResources().getDisplayMetrics().scaledDensity * textSizeSp);
            tp.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
            float contentW = text != null ? tp.measureText(text) : 0f;
            if (icon != null && icon.length() > 0) {
                float isz = dp(getContext(), 15);
                contentW += isz + (contentW > 0 ? dp(getContext(), 7) : 0);
            }
            int desiredW = (int) Math.ceil(contentW + dp(getContext(), 32));
            desiredW = Math.max(desiredW, getSuggestedMinimumWidth());
            int desiredH = Math.max((int) dp(getContext(), textSizeSp + 18), getSuggestedMinimumHeight());
            setMeasuredDimension(resolveSize(desiredW, widthMeasureSpec), resolveSize(desiredH, heightMeasureSpec));
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            float inset = pressed ? dp(getContext(), 1.2f) : 0f;
            RectF r = new RectF(inset, inset, getWidth() - inset, getHeight() - inset);
            float rad = Math.min(r.height() / 2f, dp(getContext(), 18));
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);

            if (kind == 1) {
                int c1 = pressed ? Color.rgb(0, 110, 230) : Color.rgb(10, 132, 255);
                int c2 = pressed ? Color.rgb(50, 150, 245) : Color.rgb(86, 185, 255);
                p.setShader(new LinearGradient(r.left, r.top, r.right, r.bottom, c1, c2, Shader.TileMode.CLAMP));
                canvas.drawRoundRect(r, rad, rad, p);
                p.setShader(null);
                // inner top highlight arc band
                p.setStyle(Paint.Style.STROKE);
                p.setStrokeWidth(2.2f);
                p.setColor(Color.argb(110, 255, 255, 255));
                canvas.drawRoundRect(new RectF(r.left + 2, r.top + 2, r.right - 2, r.bottom - 2), rad - 2, rad - 2, p);
            } else if (kind == 2) {
                int bg = pressed ? Color.argb(170, 255, 69, 58) : Color.argb(85, 255, 69, 58);
                p.setColor(bg);
                canvas.drawRoundRect(r, rad, rad, p);
                p.setStyle(Paint.Style.STROKE);
                p.setStrokeWidth(2f);
                p.setColor(Color.argb(150, 255, 100, 90));
                canvas.drawRoundRect(r, rad, rad, p);
            } else {
                int bg;
                if (dark) bg = pressed ? 80 : (kind == 3 ? 26 : 44);
                else bg = pressed ? 235 : (kind == 3 ? 150 : 195);
                p.setColor(Color.argb(bg, 255, 255, 255));
                canvas.drawRoundRect(r, rad, rad, p);
                p.setStyle(Paint.Style.STROKE);
                p.setStrokeWidth(2f);
                p.setShader(new LinearGradient(r.left, r.top, r.right, r.bottom,
                        Color.argb(140, 255, 255, 255), Color.argb(40, 255, 255, 255), Shader.TileMode.CLAMP));
                canvas.drawRoundRect(r, rad, rad, p);
                p.setShader(null);
            }

            int tc = kind == 1 ? Color.WHITE : (kind == 2 ? (dark ? Color.rgb(255, 120, 112) : Color.rgb(215, 40, 32)) : colText());
            tp.setColor(tc);
            tp.setTextSize(getResources().getDisplayMetrics().scaledDensity * textSizeSp);
            tp.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
            tp.setTextAlign(Paint.Align.CENTER);

            float cx = r.centerX(), cy = r.centerY();
            if (icon != null && icon.length() > 0) {
                float isz = r.height() * 0.36f;
                if (text != null && text.length() > 0) {
                    String drawText = text;
                    float tw = tp.measureText(drawText);
                    float total = isz + 10 + tw;
                    float startX = cx - total / 2f;
                    drawIcon(canvas, icon, new RectF(startX, cy - isz / 2, startX + isz, cy + isz / 2), tc);
                    tp.setTextAlign(Paint.Align.LEFT);
                    Paint.FontMetrics fm = tp.getFontMetrics();
                    canvas.drawText(drawText, startX + isz + 10, cy - (fm.ascent + fm.descent) / 2f, tp);
                } else {
                    drawIcon(canvas, icon, new RectF(cx - isz / 2, cy - isz / 2, cx + isz / 2, cy + isz / 2), tc);
                }
            } else if (text != null) {
                Paint.FontMetrics fm = tp.getFontMetrics();
                canvas.drawText(text, cx, cy - (fm.ascent + fm.descent) / 2f, tp);
            }
        }

        public static void drawIcon(Canvas canvas, String kind, RectF box, int color) {
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
            p.setStyle(Paint.Style.STROKE);
            p.setStrokeWidth(Math.max(3f, box.width() * 0.12f));
            p.setStrokeCap(Paint.Cap.ROUND);
            p.setStrokeJoin(Paint.Join.ROUND);
            p.setColor(color);
            float x = box.left, y = box.top, w = box.width(), h = box.height();
            Path path = new Path();
            if ("up".equals(kind)) {
                path.moveTo(x + w * 0.24f, y + h * 0.62f); path.lineTo(x + w * 0.5f, y + h * 0.34f); path.lineTo(x + w * 0.76f, y + h * 0.62f);
                canvas.drawPath(path, p);
            } else if ("down".equals(kind)) {
                path.moveTo(x + w * 0.24f, y + h * 0.38f); path.lineTo(x + w * 0.5f, y + h * 0.66f); path.lineTo(x + w * 0.76f, y + h * 0.38f);
                canvas.drawPath(path, p);
            } else if ("left".equals(kind)) {
                path.moveTo(x + w * 0.62f, y + h * 0.24f); path.lineTo(x + w * 0.34f, y + h * 0.5f); path.lineTo(x + w * 0.62f, y + h * 0.76f);
                canvas.drawPath(path, p);
            } else if ("right".equals(kind)) {
                path.moveTo(x + w * 0.38f, y + h * 0.24f); path.lineTo(x + w * 0.66f, y + h * 0.5f); path.lineTo(x + w * 0.38f, y + h * 0.76f);
                canvas.drawPath(path, p);
            } else if ("power".equals(kind)) {
                canvas.drawArc(new RectF(x + w * 0.2f, y + h * 0.24f, x + w * 0.8f, y + h * 0.84f), -55, 290, false, p);
                canvas.drawLine(x + w * 0.5f, y + h * 0.12f, x + w * 0.5f, y + h * 0.5f, p);
            } else if ("refresh".equals(kind)) {
                canvas.drawArc(new RectF(x + w * 0.18f, y + h * 0.18f, x + w * 0.82f, y + h * 0.82f), -60, 260, false, p);
            }
        }
    }

    /** Glass wrapper around native EditText so IME and selection work natively. */
    public static class GlassInput extends FrameLayout {
        public final EditText edit;
        private boolean focused;

        public GlassInput(Context context, String hint) {
            super(context);
            setWillNotDraw(false);
            edit = new EditText(context);
            edit.setBackgroundColor(Color.TRANSPARENT);
            edit.setTextSize(13);
            edit.setTextColor(colText());
            edit.setHintTextColor(colDim());
            edit.setHint(hint);
            edit.setSingleLine(true);
            edit.setPadding(dp(context, 14), 0, dp(context, 14), 0);
            edit.setTypeface(android.graphics.Typeface.SANS_SERIF);
            edit.setOnFocusChangeListener(new View.OnFocusChangeListener() {
                @Override
                public void onFocusChange(View v, boolean hasFocus) {
                    focused = hasFocus;
                    invalidate();
                }
            });
            addView(edit, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        }

        public void refreshTheme() {
            edit.setTextColor(colText());
            edit.setHintTextColor(colDim());
            invalidate();
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            RectF r = new RectF(0.5f, 0.5f, getWidth() - 0.5f, getHeight() - 0.5f);
            float rad = dp(getContext(), 15);
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
            p.setShader(new LinearGradient(0, 0, 0, r.bottom,
                    dark ? (focused ? Color.argb(96, 38, 58, 96) : Color.argb(66, 30, 44, 74)) : Color.argb(focused ? 245 : 210, 255, 255, 255),
                    dark ? (focused ? Color.argb(120, 22, 38, 70) : Color.argb(86, 16, 26, 48)) : Color.argb(focused ? 238 : 185, 244, 249, 255),
                    Shader.TileMode.CLAMP));
            canvas.drawRoundRect(r, rad, rad, p);
            p.setShader(null);
            p.setStyle(Paint.Style.STROKE);
            p.setStrokeWidth(focused ? dp(getContext(), 1.6f) : 2f);
            p.setColor(focused ? ACCENT_CYAN : (dark ? Color.argb(70, 255, 255, 255) : Color.argb(120, 170, 190, 220)));
            canvas.drawRoundRect(r, rad, rad, p);
        }
    }

    public static TextView label(Context ctx, String text, float sp, int color, boolean bold) {
        TextView t = new TextView(ctx);
        t.setText(text);
        t.setTextSize(sp);
        t.setTextColor(color);
        t.setGravity(Gravity.CENTER_VERTICAL);
        if (bold) t.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        t.setIncludeFontPadding(false);
        return t;
    }

    public static LinearLayout.LayoutParams lp(int w, int h, float weight) {
        return new LinearLayout.LayoutParams(w, h, weight);
    }

    /** Circular frosted icon button for D-pad. */
    public static class CircleKey extends View {
        public String icon;
        public boolean isOk;
        private boolean pressed;
        private String keyName;
        private OnKeyPressListener keyCb;
        private Runnable repeatAction;
        private final android.os.Handler handler = new android.os.Handler(android.os.Looper.getMainLooper());
        private boolean holding = false;

        public interface OnKeyPressListener { void onKey(String keyName); }

        public CircleKey(Context context, String icon, String keyName, boolean isOk) {
            super(context);
            this.icon = icon;
            this.keyName = keyName;
            this.isOk = isOk;
            setClickable(true);
        }

        public void setKeyListener(OnKeyPressListener l) { keyCb = l; }
        public void setRepeatable(boolean repeat) { this.repeatable = repeat; }
        private boolean repeatable = false;

        private final Runnable repeater = new Runnable() {
            @Override
            public void run() {
                if (holding && keyCb != null) {
                    keyCb.onKey(keyName);
                    handler.postDelayed(this, 110);
                }
            }
        };

        @Override
        public boolean onTouchEvent(MotionEvent e) {
            int a = e.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) {
                pressed = true;
                invalidate();
                performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
                if (keyCb != null) keyCb.onKey(keyName);
                if (repeatable) {
                    holding = true;
                    handler.postDelayed(repeater, 380);
                }
                return true;
            } else if (a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL) {
                pressed = false;
                holding = false;
                handler.removeCallbacks(repeater);
                invalidate();
                return true;
            }
            return super.onTouchEvent(e);
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            float cx = getWidth() / 2f, cy = getHeight() / 2f;
            float rad = Math.min(getWidth(), getHeight()) / 2f - 2f;
            if (pressed) rad -= dp(getContext(), 2);
            RectF r = new RectF(cx - rad, cy - rad, cx + rad, cy + rad);
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
            if (isOk) {
                p.setShader(new LinearGradient(r.left, r.top, r.right, r.bottom,
                        pressed ? Color.rgb(0, 110, 230) : Color.rgb(10, 132, 255),
                        pressed ? Color.rgb(45, 140, 240) : Color.rgb(90, 190, 255), Shader.TileMode.CLAMP));
                canvas.drawOval(r, p);
                p.setShader(null);
            } else {
                p.setColor(dark ? (pressed ? Color.argb(110, 255, 255, 255) : Color.argb(55, 255, 255, 255))
                                : (pressed ? Color.argb(245, 255, 255, 255) : Color.argb(195, 255, 255, 255)));
                canvas.drawOval(r, p);
                p.setStyle(Paint.Style.STROKE);
                p.setStrokeWidth(2.5f);
                p.setColor(dark ? Color.argb(110, 255, 255, 255) : Color.argb(230, 255, 255, 255));
                canvas.drawOval(r, p);
            }
            if ("ok".equals(icon)) {
                Paint t = new Paint(Paint.ANTI_ALIAS_FLAG);
                t.setColor(Color.WHITE);
                t.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
                t.setTextSize(rad * 0.58f);
                t.setTextAlign(Paint.Align.CENTER);
                Paint.FontMetrics fm = t.getFontMetrics();
                canvas.drawText("OK", cx, cy - (fm.ascent + fm.descent) / 2f, t);
            } else {
                float isz = rad * 0.92f;
                GlassButton.drawIcon(canvas, icon, new RectF(cx - isz / 2, cy - isz / 2, cx + isz / 2, cy + isz / 2), isOk ? Color.WHITE : colText());
            }
        }
    }

    /** D-pad container with cross glow ring. */
    public static class DPad extends FrameLayout {
        public DPad(Context ctx) {
            super(ctx);
            setWillNotDraw(false);
        }
        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            float cx = getWidth() / 2f, cy = getHeight() / 2f;
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
            p.setColor(dark ? Color.argb(28, 255, 255, 255) : Color.argb(85, 255, 255, 255));
            canvas.drawCircle(cx, cy, Math.min(getWidth(), getHeight()) * 0.48f, p);
            p.setStyle(Paint.Style.STROKE);
            p.setStrokeWidth(2f);
            p.setColor(dark ? Color.argb(50, 255, 255, 255) : Color.argb(140, 180, 200, 230));
            canvas.drawCircle(cx, cy, Math.min(getWidth(), getHeight()) * 0.47f, p);
        }
        @Override
        protected void onLayout(boolean changed, int l, int t, int r, int b) {
            int w = r - l, h = b - t;
            float cx = w / 2f, cy = h / 2f;
            int s = (int) (Math.min(w, h) * 0.29f);
            int okS = (int) (s * 1.08f);
            int step = (int) (Math.min(w, h) * 0.305f);
            layoutChild(0, cx, cy - step, s);
            layoutChild(1, cx - step, cy, s);
            layoutChild(2, cx + step, cy, s);
            layoutChild(3, cx, cy + step, s);
            layoutChild(4, cx, cy, okS);
        }
        private void layoutChild(int idx, float cx, float cy, int s) {
            if (idx < getChildCount()) {
                View c = getChildAt(idx);
                c.layout((int) (cx - s / 2), (int) (cy - s / 2), (int) (cx + s / 2), (int) (cy + s / 2));
            }
        }
    }

    public static class ProgressLine extends View {
        public float progress = 0f; // 0..1
        public ProgressLine(Context ctx) { super(ctx); }
        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            RectF r = new RectF(0, getHeight() * 0.2f, getWidth(), getHeight() * 0.8f);
            float rad = r.height() / 2f;
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
            p.setColor(dark ? Color.argb(50, 255, 255, 255) : Color.argb(90, 180, 198, 225));
            canvas.drawRoundRect(r, rad, rad, p);
            float pg = Math.max(0f, Math.min(1f, progress));
            if (pg > 0.001f) {
                RectF f = new RectF(r.left, r.top, r.left + r.width() * pg, r.bottom);
                p.setShader(new LinearGradient(f.left, 0, Math.max(f.right, r.left + 10), 0, ACCENT_BLUE, ACCENT_CYAN, Shader.TileMode.CLAMP));
                canvas.drawRoundRect(f, rad, rad, p);
            }
        }
    }

    /** Custom glass app list with smooth touch scroll. */
    public static class AppListView extends View {
        public final List<String> packages = new ArrayList<String>();
        public String selected = "";
        public interface Listener { void onSelect(String pkg); void onLaunch(String pkg); }
        private Listener listener;
        private float scrollY = 0f;
        private float downY = 0f, lastY = 0f;
        private boolean moved = false;
        private int hoverIdx = -1;

        public AppListView(Context ctx) {
            super(ctx);
            setWillNotDraw(false);
        }

        public void setListener(Listener l) { listener = l; }
        private float rowH() { return dp(getContext(), 54); }

        @Override
        public boolean onTouchEvent(MotionEvent e) {
            int a = e.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) {
                if (getParent() != null) getParent().requestDisallowInterceptTouchEvent(true);
                downY = lastY = e.getY();
                moved = false;
                return true;
            } else if (a == MotionEvent.ACTION_MOVE) {
                float dy = e.getY() - lastY;
                if (Math.abs(e.getY() - downY) > dp(getContext(), 8)) moved = true;
                if (moved) {
                    scrollY -= dy;
                    clampScroll();
                    invalidate();
                }
                lastY = e.getY();
                return true;
            } else if (a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL) {
                if (getParent() != null) getParent().requestDisallowInterceptTouchEvent(false);
                if (a == MotionEvent.ACTION_UP && !moved) {
                    int idx = (int) ((e.getY() + scrollY) / rowH());
                    if (idx >= 0 && idx < packages.size()) {
                        float ly = idx * rowH() - scrollY;
                        boolean onBtn = e.getX() >= getWidth() - dp(getContext(), 86) && e.getY() >= ly + dp(getContext(), 12) && e.getY() <= ly + dp(getContext(), 44);
                        selected = packages.get(idx);
                        if (onBtn) { if (listener != null) listener.onLaunch(selected); }
                        else { if (listener != null) listener.onSelect(selected); }
                        performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
                    }
                }
                invalidate();
                return true;
            }
            return super.onTouchEvent(e);
        }

        private void clampScroll() {
            float max = Math.max(0, packages.size() * rowH() - getHeight());
            if (scrollY < 0) scrollY = 0;
            if (scrollY > max) scrollY = max;
        }

        @Override
        protected void onSizeChanged(int w, int h, int oldw, int oldh) {
            super.onSizeChanged(w, h, oldw, oldh);
            clampScroll();
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            RectF box = new RectF(0.5f, 0.5f, getWidth() - 0.5f, getHeight() - 0.5f);
            Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
            p.setColor(dark ? Color.argb(50, 10, 16, 30) : Color.argb(115, 255, 255, 255));
            canvas.drawRoundRect(box, dp(getContext(), 16), dp(getContext(), 16), p);
            p.setStyle(Paint.Style.STROKE);
            p.setStrokeWidth(2f);
            p.setColor(dark ? Color.argb(45, 255, 255, 255) : Color.argb(120, 190, 205, 230));
            canvas.drawRoundRect(box, dp(getContext(), 16), dp(getContext(), 16), p);

            canvas.save();
            canvas.clipRect(2, 2, getWidth() - 2, getHeight() - 2);

            if (packages.isEmpty()) {
                Paint tp = new Paint(Paint.ANTI_ALIAS_FLAG);
                tp.setColor(colDim());
                tp.setTextSize(getResources().getDisplayMetrics().scaledDensity * 13);
                tp.setTextAlign(Paint.Align.CENTER);
                canvas.drawText(strEmpty, getWidth() / 2f, getHeight() / 2f, tp);
                canvas.restore();
                return;
            }

            float rh = rowH();
            float pad = dp(getContext(), 8);
            for (int i = 0; i < packages.size(); i++) {
                float y = i * rh - scrollY;
                if (y > getHeight() || y + rh < 0) continue;
                String pkg = packages.get(i);
                boolean sel = pkg.equals(selected);

                if (sel) {
                    Paint sp = new Paint(Paint.ANTI_ALIAS_FLAG);
                    sp.setShader(new LinearGradient(0, y, getWidth(), y,
                            dark ? Color.argb(120, 10, 132, 255) : Color.argb(90, 10, 132, 255),
                            dark ? Color.argb(50, 100, 210, 255) : Color.argb(35, 100, 210, 255), Shader.TileMode.CLAMP));
                    canvas.drawRoundRect(new RectF(5, y + 3, getWidth() - 5, y + rh - 3), dp(getContext(), 12), dp(getContext(), 12), sp);
                }

                // letter icon tile
                float iconS = dp(getContext(), 34);
                float ix = pad + dp(getContext(), 4);
                float iy = y + (rh - iconS) / 2;
                Paint ib = new Paint(Paint.ANTI_ALIAS_FLAG);
                ib.setColor(sel ? ACCENT_BLUE : (dark ? Color.argb(85, 110, 165, 255) : Color.argb(90, 80, 155, 245)));
                canvas.drawRoundRect(new RectF(ix, iy, ix + iconS, iy + iconS), dp(getContext(), 10), dp(getContext(), 10), ib);

                String shortName = pkg.contains(".") ? pkg.substring(pkg.lastIndexOf('.') + 1) : pkg;
                Paint tp = new Paint(Paint.ANTI_ALIAS_FLAG);
                tp.setColor(Color.WHITE);
                tp.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
                tp.setTextSize(getResources().getDisplayMetrics().scaledDensity * 14);
                tp.setTextAlign(Paint.Align.CENTER);
                canvas.drawText(shortName.substring(0, 1).toUpperCase(java.util.Locale.US), ix + iconS / 2, iy + iconS / 2 + tp.getTextSize() * 0.36f, tp);

                // launch button
                float bw = dp(getContext(), 62), bh = dp(getContext(), 31);
                RectF br = new RectF(getWidth() - bw - dp(getContext(), 14), y + (rh - bh) / 2, getWidth() - dp(getContext(), 14), y + (rh + bh) / 2);
                Paint bpb = new Paint(Paint.ANTI_ALIAS_FLAG);
                bpb.setColor(dark ? Color.argb(70, 255, 255, 255) : Color.argb(235, 255, 255, 255));
                canvas.drawRoundRect(br, bh / 2, bh / 2, bpb);
                bpb.setStyle(Paint.Style.STROKE);
                bpb.setStrokeWidth(1.5f);
                bpb.setColor(dark ? Color.argb(110, 130, 200, 255) : Color.argb(160, 10, 132, 255));
                canvas.drawRoundRect(br, bh / 2, bh / 2, bpb);

                Paint bpt = new Paint(Paint.ANTI_ALIAS_FLAG);
                bpt.setColor(dark ? ACCENT_CYAN : Color.rgb(0, 110, 225));
                bpt.setTextSize(getResources().getDisplayMetrics().scaledDensity * 12);
                bpt.setTextAlign(Paint.Align.CENTER);
                bpt.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
                canvas.drawText(ellipsize(bpt, strLaunch, bw - dp(getContext(), 8)), br.centerX(), br.centerY() + bpt.getTextSize() * 0.35f, bpt);

                float tx = ix + iconS + dp(getContext(), 10);
                float maxTw = br.left - tx - dp(getContext(), 8);
                Paint nt = new Paint(Paint.ANTI_ALIAS_FLAG);
                nt.setColor(colText());
                nt.setTextSize(getResources().getDisplayMetrics().scaledDensity * 13);
                nt.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
                String dispShort = ellipsize(nt, shortName, maxTw);
                canvas.drawText(dispShort, tx, y + rh * 0.40f, nt);

                Paint pt = new Paint(Paint.ANTI_ALIAS_FLAG);
                pt.setColor(colSub());
                pt.setTextSize(getResources().getDisplayMetrics().scaledDensity * 11);
                canvas.drawText(ellipsize(pt, pkg, maxTw), tx, y + rh * 0.73f, pt);
            }
            canvas.restore();
        }

        private static String ellipsize(Paint p, String s, float maxW) {
            if (maxW <= 0 || p.measureText(s) <= maxW) return s;
            String ell = "…";
            int lo = 0, hi = s.length();
            while (lo < hi) {
                int mid = (lo + hi + 1) / 2;
                if (p.measureText(s.substring(0, mid) + ell) <= maxW) lo = mid;
                else hi = mid - 1;
            }
            return s.substring(0, Math.max(1, lo)) + ell;
        }
    }
}
