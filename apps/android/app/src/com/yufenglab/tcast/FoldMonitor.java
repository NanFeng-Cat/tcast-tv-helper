package com.yufenglab.tcast;

import android.app.Activity;
import android.os.Handler;
import android.os.Looper;

import androidx.core.util.Consumer;
import androidx.window.java.layout.WindowInfoTrackerCallbackAdapter;
import androidx.window.layout.DisplayFeature;
import androidx.window.layout.FoldingFeature;
import androidx.window.layout.WindowInfoTracker;
import androidx.window.layout.WindowLayoutInfo;

import java.util.List;
import java.util.concurrent.Executor;

/**
 * Physical hinge monitor via Jetpack WindowManager.
 * Reports fold state ONLY from FoldingFeature (never from screen ratio).
 * Also exposes hingeCount / allHingesFlat for tri-fold hardware (two physical hinges).
 */
public class FoldMonitor {
    public static final int NO_HINGE = 0;
    public static final int HINGE_FLAT = 1;
    public static final int HINGE_PARTIAL = 2;

    public interface Listener {
        void onFoldChanged(int state, String detail, boolean hasPhysicalHingeEvidence);
    }

    private final Activity activity;
    private final Listener listener;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private WindowInfoTrackerCallbackAdapter adapter;
    private Consumer<WindowLayoutInfo> consumer;
    private int lastState = -999;
    private String lastDetail = "";
    private boolean everSawHinge = false;

    public volatile int hingeCount = 0;
    public volatile boolean allHingesFlat = false;

    public FoldMonitor(Activity activity, Listener listener) {
        this.activity = activity;
        this.listener = listener;
    }

    public void start() {
        try {
            WindowInfoTracker tracker = WindowInfoTracker.getOrCreate(activity);
            adapter = new WindowInfoTrackerCallbackAdapter(tracker);
            consumer = new Consumer<WindowLayoutInfo>() {
                @Override
                public void accept(WindowLayoutInfo info) {
                    handleInfo(info);
                }
            };
            Executor mainExec = new Executor() {
                @Override
                public void execute(Runnable command) {
                    mainHandler.post(command);
                }
            };
            adapter.addWindowLayoutInfoListener(activity, mainExec, consumer);
        } catch (Throwable t) {
            emit(NO_HINGE, "当前系统未提供铰链扩展接口", false);
        }
    }

    public void stop() {
        try {
            if (adapter != null && consumer != null) adapter.removeWindowLayoutInfoListener(consumer);
        } catch (Throwable ignored) { }
        adapter = null;
        consumer = null;
    }

    private void handleInfo(WindowLayoutInfo info) {
        try {
            int count = 0;
            int flatCount = 0;
            FoldingFeature first = null;
            List<DisplayFeature> features = info != null ? info.getDisplayFeatures() : null;
            if (features != null) {
                for (DisplayFeature df : features) {
                    if (df instanceof FoldingFeature) {
                        FoldingFeature ff = (FoldingFeature) df;
                        if (first == null) first = ff;
                        count++;
                        if (ff.getState() == FoldingFeature.State.FLAT) flatCount++;
                    }
                }
            }
            hingeCount = count;
            allHingesFlat = count > 0 && flatCount == count;

            if (first != null) {
                everSawHinge = true;
                FoldingFeature.State st = first.getState();
                if (allHingesFlat || (count == 1 && st == FoldingFeature.State.FLAT)) {
                    emit(HINGE_FLAT, count >= 2 ? ("双铰链 FLAT · 三折叠已全展开 (" + count + ")") : "FLAT · 铰链已完全展开", true);
                } else if (st == FoldingFeature.State.HALF_OPENED) {
                    emit(HINGE_PARTIAL, "HALF_OPENED · 半折悬停（未完全展开）", true);
                } else {
                    emit(HINGE_PARTIAL, String.valueOf(st), true);
                }
            } else {
                hingeCount = 0;
                allHingesFlat = false;
                if (everSawHinge) {
                    emit(NO_HINGE, "当前未显示内屏铰链（可能已合拢切换至外屏）", true);
                } else {
                    emit(NO_HINGE, "当前窗口无铰链特征", false);
                }
            }
        } catch (Throwable t) {
            emit(NO_HINGE, "铰链读取异常: " + t.getClass().getSimpleName(), everSawHinge);
        }
    }

    private void emit(int state, String detail, boolean hingeEvidence) {
        if (state == lastState && detail.equals(lastDetail)) return;
        lastState = state;
        lastDetail = detail;
        if (listener != null) listener.onFoldChanged(state, detail, hingeEvidence);
    }
}
