import UIAbility from '@ohos.app.ability.UIAbility';
import window from '@ohos.window';
import hilog from '@ohos.hilog';

export class WindowHolder {
  public static mainWin: window.Window | null = null;

  public static setOrientation(orientation: window.Orientation): void {
    try {
      if (WindowHolder.mainWin !== null) {
        WindowHolder.mainWin.setPreferredOrientation(orientation);
      }
    } catch (e) {}
  }
}

export default class EntryAbility extends UIAbility {
  onCreate(): void {
    try {
      hilog.info(0x0000, 'TCast', 'EntryAbility onCreate');
    } catch (e) {}
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      windowStage.getMainWindow().then((w: window.Window) => {
        WindowHolder.mainWin = w;
        try {
          w.setWindowLayoutFullScreen(false);
        } catch (e) {}
      }).catch(() => {});
    } catch (e) {}

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        try {
          hilog.error(0x0000, 'TCast', 'loadContent failed: %{public}s', JSON.stringify(err));
        } catch (e) {}
      }
    });
  }

  onWindowStageDestroy(): void {
    WindowHolder.mainWin = null;
  }

  onForeground(): void {}

  onBackground(): void {}

  onDestroy(): void {}
}
