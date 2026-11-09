#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>
#include <shellapi.h>

#include "win32_window.h"

namespace niran {
class WindowsBackendBridge;
}

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // Present only after saved native bounds are applied, before requesting paint.
  void PresentStartup();
  bool RestartRequested() const { return restart_requested_; }
  bool RestartAsAdministrator() const { return restart_as_administrator_; }

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  bool AddTrayIcon();
  void RemoveTrayIcon();
  void ShowFromTray();
  void ShowTrayMenu();
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<niran::WindowsBackendBridge> windows_backend_;
  NOTIFYICONDATAW tray_icon_{};
  bool tray_added_ = false;
  bool exit_requested_ = false;
  bool restart_requested_ = false;
  bool restart_as_administrator_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
