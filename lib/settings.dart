import '../../src/data/data_provider.dart';
import '../../src/design/app_theme.dart';

class Settings {
  static late DataProvider dataProvider;

  /// Активная тема. По умолчанию — fresh (lime green).
  static set themeId(AppThemeId value) {
    dataProvider.stringBox.put('themeId', value.name);
  }

  static AppThemeId get themeId {
    final v = dataProvider.stringBox.get('themeId');
    if (v == null) return AppTheme.defaultThemeId;
    return AppThemeId.values.firstWhere(
      (x) => x.name == v,
      orElse: () => AppTheme.defaultThemeId,
    );
  }

  static set qrResultShowTasksFirst(bool value) {
    dataProvider.stringBox.put('qrResultShowTasksFirst', value ? "1" : "0");
  }

  static bool get qrResultShowTasksFirst {
    var v = dataProvider.stringBox.get('qrResultShowTasksFirst');
    return v != null && v == "1";
  }

  static set qrResultShowSimplifiedView(bool value) {
    dataProvider.stringBox.put('qrResultShowSimplifiedView', value ? "1" : "0");
  }

  static bool get qrResultShowSimplifiedView {
    var v = dataProvider.stringBox.get('qrResultShowSimplifiedView');
    return v != null && v == "1";
  }

  static set notificationsHideRead(bool value) {
    dataProvider.stringBox.put('notificationsHideRead', value ? "1" : "0");
  }

  static bool get notificationsHideRead {
    var v = dataProvider.stringBox.get('notificationsHideRead');
    return v != null && v == "1";
  }

  /// Включены ли фоновые push-уведомления. По умолчанию — да. Пользователь
  /// может отключить их из «Настройки уведомлений», тогда foreground-сервис
  /// не поднимается ни на старте, ни watchdog'ом.
  static set pushEnabled(bool value) {
    dataProvider.stringBox.put('pushEnabled', value ? "1" : "0");
  }

  static bool get pushEnabled {
    var v = dataProvider.stringBox.get('pushEnabled');
    // null → по умолчанию включено.
    return v == null || v == "1";
  }

  static set onboardingCompleted(bool value) {
    dataProvider.accountStateBox
        .put('onboardingCompleted', value ? "1" : "0");
  }

  static bool get onboardingCompleted {
    final scoped = dataProvider.accountStateBox.get('onboardingCompleted');
    return scoped != null && scoped == "1";
  }

  static set onboardingInProgress(bool value) {
    dataProvider.accountStateBox
        .put('onboardingInProgress', value ? "1" : "0");
  }

  static bool get onboardingInProgress {
    final v = dataProvider.accountStateBox.get('onboardingInProgress');
    return v != null && v == "1";
  }

  static set onboardingStep(int value) {
    dataProvider.accountStateBox.put('onboardingStep', value.toString());
  }

  static int get onboardingStep {
    final v = dataProvider.accountStateBox.get('onboardingStep');
    return v != null ? int.tryParse(v) ?? 0 : 0;
  }

  static void resetOnboarding() {
    onboardingCompleted = false;
    onboardingInProgress = false;
    onboardingStep = 0;
  }
}
