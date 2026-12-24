#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <shobjidl.h>
#include <wrl/client.h>

#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

#include "win32_window.h"
#include "win_smtc.h"

inline constexpr const wchar_t kPolyMainWindowProp[] = L"CyderMainWindow";
inline constexpr const wchar_t kPolyWindowTitle[] = L"Waveform";
inline constexpr const wchar_t kPolyAppUserModelId[] =
    L"Cyder";

// A window that hosts the Waveform Flutter view and Windows OS integration
// (tray icon, close-to-tray, global media hotkeys, DWM dark frame).
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void SetupMethodChannel();
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void InvokeChannelMethod(
      const std::string& method,
      std::unique_ptr<flutter::EncodableValue> arguments);

  void InitTray(const std::wstring& tooltip);
  void UpdateTrayTooltip(const std::wstring& tooltip);
  void RemoveTrayIcon();
  void ShowTrayMenu(HWND hwnd);

  struct CustomHotkeySpec {
    std::string action;
    UINT vk = 0;
    UINT modifiers = 0;
  };

  flutter::EncodableMap RegisterMediaHotkeys(
      bool enabled,
      const std::vector<CustomHotkeySpec>* custom_bindings);
  void UnregisterMediaHotkeys();

  void ShowAndFocusWindow();
  void HideToTray();
  void TrimProcessMemory();
  void EmitWindowStateChanged(bool maximized, bool minimized, bool focused);
  void QuitApplication();

  // The small always-on-top player. It is this same window, resized.
  void SetMiniPlayer(bool enabled, int width, int height);

  // Previous, play/pause and next under the taskbar thumbnail.
  void AddThumbButtons();
  void UpdateThumbButtons();
  void FillThumbButtons(THUMBBUTTON (&buttons)[3]);
  void ApplyTaskbarWindowProperties(HWND hwnd,
                                    const std::wstring& explicit_launcher = {});
  void ClearTaskbarWindowProperties(HWND hwnd);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // MethodChannel('poly/windows') bridging Win32 tray/hotkeys.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      windows_channel_;

  bool tray_added_ = false;
  bool tray_initialized_ = false;
  bool close_to_tray_ = true;
  bool hotkeys_enabled_ = false;
  bool quitting_ = false;
  bool window_focused_ = true;
  bool taskbar_props_applied_ = false;
  std::wstring tray_tooltip_ = L"Waveform";
  HICON tray_icon_ = nullptr;
  UINT taskbar_created_msg_ = 0;
  UINT taskbar_button_created_msg_ = 0;
  Microsoft::WRL::ComPtr<ITaskbarList3> taskbar_;
  HICON thumb_icons_[4] = {};  // previous, play, pause, next
  bool playing_ = false;
  bool start_hidden_ = false;
  SIZE mini_size_ = {};  // logical pixels; zero when the window is normal
  WINDOWPLACEMENT normal_placement_ = {};
  RECT mini_rect_ = {};  // where the mini player was last left
  // Texts of the tray menu and the thumbnail buttons, in the app's language.
  std::unordered_map<std::string, std::wstring> labels_;
  std::unordered_map<int, std::string> custom_hotkey_actions_;
  WinSmtc win_smtc_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
