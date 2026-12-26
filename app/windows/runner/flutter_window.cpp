#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 72;
using Value = flutter::EncodableValue;

std::wstring MenuLabel(const std::string& label) {
  const int size =
      MultiByteToWideChar(CP_UTF8, 0, label.c_str(), -1, nullptr, 0);
  if (!size) return {};
  std::wstring text(size, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, label.c_str(), -1, text.data(), size);
  text.pop_back();
  // A literal ampersand in an artist name is not a menu accelerator.
  for (size_t i = 0; (i = text.find(L'&', i)) != std::wstring::npos; i += 2) {
    text.insert(i, 1, L'&');
  }
  return text;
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
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  InitTray();

  flutter_controller_->engine()->SetNextFrameCallback([&]() { this->Show(); });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  RemoveTray();
  tray_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::InitTray() {
  taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
  tray_icon_.cbSize = sizeof(tray_icon_);
  tray_icon_.hWnd = GetHandle();
  tray_icon_.uID = 1;
  tray_icon_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_icon_.uCallbackMessage = kTrayMessage;
  tray_icon_.hIcon = static_cast<HICON>(LoadImageW(
      GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_SHARED));
  wcscpy_s(tray_icon_.szTip, _countof(tray_icon_.szTip), L"MusicBox");
  tray_channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      flutter_controller_->engine()->messenger(), "musicbox/tray",
      &flutter::StandardMethodCodec::GetInstance());
  tray_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "menu") {
      tray_menu_ = std::get<flutter::EncodableList>(*call.arguments());
      result->Success();
    } else if (call.method_name() == "install") {
      tray_installed_ =
          tray_icon_.hIcon &&
          Shell_NotifyIconW(tray_installed_ ? NIM_MODIFY : NIM_ADD,
                            &tray_icon_);
      result->Success(Value(tray_installed_));
    } else if (call.method_name() == "remove") {
      RemoveTray();
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
}

void FlutterWindow::RemoveTray() {
  if (tray_installed_) Shell_NotifyIconW(NIM_DELETE, &tray_icon_);
  tray_installed_ = false;
}

void FlutterWindow::TrayAction(const std::string& action) {
  if (tray_channel_) {
    tray_channel_->InvokeMethod("select", std::make_unique<Value>(action));
  }
}

void FlutterWindow::ShowTrayMenu(HWND hwnd) {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  // TrackPopupMenu runs a nested message loop. Keep a snapshot of the actions.
  const auto rows = tray_menu_;
  for (size_t i = 0; i < rows.size(); ++i) {
    const auto& row = std::get<flutter::EncodableList>(rows[i]);
    const auto label = MenuLabel(std::get<std::string>(row[1]));
    UINT flags = std::get<bool>(row[2]) ? MF_STRING : MF_GRAYED;
    AppendMenuW(menu, label.empty() ? MF_SEPARATOR : flags, i + 1,
                label.c_str());
  }
  POINT cursor{};
  GetCursorPos(&cursor);
  SetForegroundWindow(hwnd);
  const UINT id = TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON | TPM_BOTTOMALIGN,
      cursor.x, cursor.y, 0, hwnd, nullptr);
  DestroyMenu(menu);
  PostMessageW(hwnd, WM_NULL, 0, 0);
  if (id > 0 && id <= rows.size()) {
    const auto& row = std::get<flutter::EncodableList>(rows[id - 1]);
    TrayAction(std::get<std::string>(row[0]));
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kTrayMessage && tray_installed_) {
    if (lparam == WM_LBUTTONUP) TrayAction("show");
    if (lparam == WM_RBUTTONUP) ShowTrayMenu(hwnd);
    return 0;
  }
  if (taskbar_created_ && message == taskbar_created_ && tray_installed_) {
    // Explorer recreates the notification area after a shell restart.
    tray_installed_ = Shell_NotifyIconW(NIM_ADD, &tray_icon_) != FALSE;
    tray_channel_->InvokeMethod("available",
                                std::make_unique<Value>(tray_installed_));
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
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
