#include "flutter_window.h"
#include "window_size_limits.h"

#include <optional>
#include <iterator>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"
#include "startup_trace.h"
#include "startup_window.h"
#include "windows/native/windows_backend_bridge.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kTrayOpen = 41001;
constexpr UINT kTrayStatus = 41002;
constexpr UINT kTraySetProxy = 41003;
constexpr UINT kTrayClearProxy = 41004;
constexpr UINT kTrayTun = 41005;
constexpr UINT kTrayExit = 41006;
constexpr wchar_t kWindowStateKey[] = L"Software\\niraN\\Window";

constexpr wchar_t kExitLabel[] = L"Exit";

HBITMAP CreateExitMenuIcon(HWND window) {
  constexpr int kGrid = 16;
  const UINT dpi = GetDpiForWindow(window);
  const int size = std::max(16, MulDiv(kGrid, dpi ? dpi : 96, 96));
  BITMAPINFO bitmap{};
  bitmap.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bitmap.bmiHeader.biWidth = size;
  bitmap.bmiHeader.biHeight = -size;
  bitmap.bmiHeader.biPlanes = 1;
  bitmap.bmiHeader.biBitCount = 32;
  bitmap.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  const HBITMAP icon = CreateDIBSection(nullptr, &bitmap, DIB_RGB_COLORS,
                                        &bits, nullptr, 0);
  if (icon == nullptr) return nullptr;
  HIGHCONTRASTW contrast = {sizeof(contrast)};
  SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0);
  const COLORREF color = (contrast.dwFlags & HCF_HIGHCONTRASTON)
      ? GetSysColor(COLOR_MENUTEXT) : RGB(207, 53, 62);
  const uint32_t ink = 0xff000000u | (GetRValue(color) << 16) |
                       (GetGValue(color) << 8) | GetBValue(color);
  auto* pixels = static_cast<uint32_t*>(bits);
  for (int y = 0; y < size; ++y) {
    for (int x = 0; x < size; ++x) {
      const int row = y * kGrid / size;
      const int column = x * kGrid / size;
      const bool border = (column == 2 && row >= 3 && row <= 12) ||
          ((row == 3 || row == 12) && column >= 2 && column <= 6);
      const bool arrow = ((row == 7 || row == 8) && column >= 5 && column <= 13) ||
          (row >= 5 && row <= 10 && column == 13 - (std::abs(15 - 2 * row) / 2));
      pixels[y * size + x] = border || arrow ? ink : 0;
    }
  }
  return icon;
}

void SaveWindowBounds(HWND window) {
  WINDOWPLACEMENT placement = {sizeof(placement)};
  if (!GetWindowPlacement(window, &placement)) return;
  const RECT& bounds = placement.rcNormalPosition;
  const DWORD values[] = {
      static_cast<DWORD>(bounds.left), static_cast<DWORD>(bounds.top),
      static_cast<DWORD>(bounds.right - bounds.left),
      static_cast<DWORD>(bounds.bottom - bounds.top)};
  constexpr const wchar_t* names[] = {L"X", L"Y", L"Width", L"Height"};
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kWindowStateKey, 0, nullptr, 0,
                      KEY_WRITE, nullptr, &key, nullptr) != ERROR_SUCCESS) {
    return;
  }
  for (size_t index = 0; index < std::size(values); ++index) {
    RegSetValueExW(key, names[index], 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&values[index]),
                   sizeof(values[index]));
  }
  RegCloseKey(key);
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  niran::TraceNativeStartup("engine_created");
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  niran::TraceNativeStartup("plugins_registered");
  windows_backend_ = std::make_unique<niran::WindowsBackendBridge>(
      flutter_controller_->engine()->messenger(), GetHandle());
  niran::TraceNativeStartup("native_bridge_ready");
  AddTrayIcon();
  niran::TraceNativeStartup("tray_ready");
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  return true;
}

void FlutterWindow::PresentStartup() {
  niran::PresentStartupWindow(GetHandle(), [this]() {
    niran::TraceNativeStartup("window_presented");
    flutter_controller_->engine()->SetNextFrameCallback([]() {
      niran::TraceNativeStartup("window_first_frame_shown");
    });
    flutter_controller_->ForceRedraw();
  });
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  if (windows_backend_) {
    windows_backend_->Shutdown();
    windows_backend_ = nullptr;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_SYSCOMMAND && (wparam & 0xfff0) == SC_MAXIMIZE) {
    return 0;
  }
  if (message == WM_WINDOWPOSCHANGING && !IsIconic(hwnd)) {
    auto* position = reinterpret_cast<WINDOWPOS*>(lparam);
    if ((position->flags & SWP_NOSIZE) == 0) {
      RECT current{};
      GetWindowRect(hwnd, &current);
      const bool moving = (position->flags & SWP_NOMOVE) == 0;
      const int x = moving ? position->x : current.left;
      const int y = moving ? position->y : current.top;
      RECT proposed = {x, y,
          niran::SafeWindowEdge(x, std::max(1, position->cx)),
          niran::SafeWindowEdge(y, std::max(1, position->cy))};
      const auto limits = niran::GetWindowSizeLimits(
          hwnd, MonitorFromRect(&proposed, MONITOR_DEFAULTTONEAREST), true);
      position->cx = std::min(position->cx, limits.max_width);
      position->cy = std::min(position->cy, limits.max_height);
    }
  }
  if (message == WM_GETMINMAXINFO) {
    auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
    const auto sizes = niran::GetWindowSizeLimits(
        hwnd, MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
    limits->ptMinTrackSize = {sizes.min_width, sizes.min_height};
    limits->ptMaxTrackSize = {sizes.max_width, sizes.max_height};
    return 0;
  }
  if (message == niran::WindowsBackendBridge::kAsyncCompletionMessage &&
      windows_backend_) {
    return windows_backend_->HandleAsyncCompletion(lparam) ? 0 : 1;
  }
  if (message == niran::WindowsBackendBridge::kExitApplicationMessage) {
    restart_requested_ = wparam != 0;
    restart_as_administrator_ = wparam == 2;
    SaveWindowBounds(hwnd);
    exit_requested_ = true;
    if (windows_backend_) windows_backend_->Shutdown();
    DestroyWindow(hwnd);
    return 0;
  }
  if (message == kTrayMessage) {
    if (LOWORD(lparam) == WM_LBUTTONUP) {
      ShowFromTray();
    } else if (LOWORD(lparam) == WM_RBUTTONUP ||
               LOWORD(lparam) == WM_CONTEXTMENU) {
      ShowTrayMenu();
    }
    return 0;
  }
  if (message == WM_CLOSE && !exit_requested_) {
    SaveWindowBounds(hwnd);
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_EXITSIZEMOVE:
      SaveWindowBounds(hwnd);
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

bool FlutterWindow::AddTrayIcon() {
  tray_icon_ = {};
  tray_icon_.cbSize = sizeof(tray_icon_);
  tray_icon_.hWnd = GetHandle();
  tray_icon_.uID = 1;
  tray_icon_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  tray_icon_.uCallbackMessage = kTrayMessage;
  tray_icon_.hIcon = LoadIconW(GetModuleHandleW(nullptr),
                               MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(tray_icon_.szTip, L"niraN");
  tray_added_ = Shell_NotifyIconW(NIM_ADD, &tray_icon_) == TRUE;
  if (tray_added_) {
    tray_icon_.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &tray_icon_);
  }
  return tray_added_;
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_added_) return;
  Shell_NotifyIconW(NIM_DELETE, &tray_icon_);
  tray_added_ = false;
  if (tray_icon_.hIcon) DestroyIcon(tray_icon_.hIcon);
  tray_icon_.hIcon = nullptr;
}

void FlutterWindow::ShowFromTray() {
  ShowWindow(GetHandle(), SW_RESTORE);
  SetForegroundWindow(GetHandle());
}

void FlutterWindow::ShowTrayMenu() {
  if (!windows_backend_) return;
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  const bool tun = windows_backend_->IsTunRunning();
  const bool core = tun || windows_backend_->IsCoreRunning();
  const auto proxy = windows_backend_->ProxyState();
  const std::wstring status = core
                                  ? (tun ? L"Status: Core + TUN running"
                                         : L"Status: Core running")
                                  : L"Status: Core stopped";
  AppendMenuW(menu, MF_STRING, kTrayOpen, L"Open niraN");
  SetMenuDefaultItem(menu, kTrayOpen, FALSE);
  AppendMenuW(menu, MF_STRING | MF_GRAYED, kTrayStatus, status.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu,
              MF_STRING | (proxy == niran::SystemProxyState::kNiran
                               ? MF_CHECKED
                               : MF_UNCHECKED),
              kTraySetProxy, L"Set System Proxy");
  AppendMenuW(menu,
              MF_STRING | (proxy == niran::SystemProxyState::kClear
                               ? MF_CHECKED
                               : MF_UNCHECKED),
              kTrayClearProxy, L"Clear System Proxy");
  AppendMenuW(menu, MF_STRING | (tun ? MF_CHECKED : MF_UNCHECKED), kTrayTun,
              L"TUN Mode");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kTrayExit, kExitLabel);
  const HBITMAP exit_icon = CreateExitMenuIcon(GetHandle());
  if (exit_icon) {
    MENUITEMINFOW exit_style = {sizeof(exit_style)};
    exit_style.fMask = MIIM_BITMAP;
    exit_style.hbmpItem = exit_icon;
    SetMenuItemInfoW(menu, kTrayExit, FALSE, &exit_style);
  }
  POINT cursor{};
  GetCursorPos(&cursor);
  SetForegroundWindow(GetHandle());
  const UINT command = TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, cursor.x, cursor.y,
      0, GetHandle(), nullptr);
  DestroyMenu(menu);
  if (exit_icon) DeleteObject(exit_icon);
  switch (command) {
    case kTrayOpen:
      ShowFromTray();
      break;
    case kTraySetProxy:
      windows_backend_->RequestTrayAction("setProxy");
      break;
    case kTrayClearProxy:
      windows_backend_->RequestTrayAction("clearProxy");
      break;
    case kTrayTun:
      windows_backend_->RequestTrayAction("toggleTun");
      break;
    case kTrayExit:
      exit_requested_ = true;
      windows_backend_->Shutdown();
      DestroyWindow(GetHandle());
      break;
  }
}
