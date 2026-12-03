#ifndef SECURITY_WIN32
#define SECURITY_WIN32
#endif

#include "windows/native/windows_backend_bridge.h"

#include <flutter/encodable_value.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <windows.h>
#include <mmsystem.h>
#include <wincrypt.h>
#include <security.h>
#include <netlistmgr.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Networking.Connectivity.h>
#include <winrt/Windows.Security.Cryptography.h>
#include <winrt/Windows.System.Profile.h>

#include <algorithm>
#include <array>
#include <cstdlib>
#include <lmcons.h>
#include <functional>
#include <memory>
#include <optional>
#include <sstream>
#include <string>
#include <utility>

#include "private_config.h"
#include "windows/runner/window_size_limits.h"
#include "windows/runner/startup_trace.h"

namespace niran {
namespace {

// Keep profile names and identifiers local to this ephemeral stability token.
// Only the coarse adapter category is used for persisted suggestions.
void AddAetherNetworkState(flutter::EncodableMap& values) {
  using namespace winrt::Windows::Networking::Connectivity;
  using Network = std::pair<std::string, std::string>;
  const auto network = [](const ConnectionProfile& profile)
      -> std::optional<Network> {
    if (!profile || profile.GetNetworkConnectivityLevel() ==
                        NetworkConnectivityLevel::None) {
      return std::nullopt;
    }
    const auto adapter = profile.NetworkAdapter();
    if (!adapter) return std::nullopt;

    std::string kind;
    if (profile.IsWlanConnectionProfile()) {
      kind = "wifi";
    } else if (profile.IsWwanConnectionProfile()) {
      kind = "mobile";
    } else if (adapter.IanaInterfaceType() == 6) {
      kind = "ethernet";
    } else {
      return std::nullopt;
    }
    const auto id = winrt::to_hstring(adapter.NetworkAdapterId());
    const auto name = profile.ProfileName();
    const auto token = std::hash<std::wstring>{}(
        std::wstring(id.c_str()) + L":" + name.c_str());
    return Network{kind, std::to_string(token)};
  };

  try {
    auto current = network(NetworkInformation::GetInternetConnectionProfile());
    if (!current) {
      for (const auto& profile : NetworkInformation::GetConnectionProfiles()) {
        const auto candidate = network(profile);
        if (!candidate) continue;
        if (current && current != candidate) return;
        current = candidate;
      }
    }
    if (!current) return;
    values[flutter::EncodableValue("aetherNetworkKind")] =
        flutter::EncodableValue(current->first);
    values[flutter::EncodableValue("aetherNetworkToken")] =
        flutter::EncodableValue(current->second);
  } catch (const winrt::hresult_error&) {
    // Windows can withhold network details while a profile is changing.
  }
}

bool IsFeedbackWave(const std::vector<uint8_t>& bytes) {
  // Both bundled cues are short PCM recordings. The Codex stereo recording
  // is 109686 bytes, so the old 64 KiB limit silently excluded it.
  if (bytes.size() < 44 || bytes.size() > 1024 * 1024 ||
      !std::equal(bytes.begin(), bytes.begin() + 4, "RIFF") ||
      !std::equal(bytes.begin() + 8, bytes.begin() + 12, "WAVE")) {
    return false;
  }
  const auto read16 = [&](size_t offset) -> uint16_t {
    return static_cast<uint16_t>(bytes[offset]) |
           (static_cast<uint16_t>(bytes[offset + 1]) << 8);
  };
  const auto read32 = [&](size_t offset) -> uint32_t {
    return static_cast<uint32_t>(read16(offset)) |
           (static_cast<uint32_t>(read16(offset + 2)) << 16);
  };
  if (read32(4) != bytes.size() - 8) return false;
  bool format_valid = false;
  uint16_t block_align = 0;
  uint32_t data_size = 0;
  size_t offset = 12;
  while (offset + 8 <= bytes.size()) {
    const uint32_t size = read32(offset + 4);
    const size_t content = offset + 8;
    if (size > bytes.size() - content) return false;
    if (std::equal(bytes.begin() + offset, bytes.begin() + offset + 4,
                   "fmt ")) {
      if (size < 16) return false;
      const uint16_t channels = read16(content + 2);
      const uint32_t rate = read32(content + 4);
      block_align = read16(content + 12);
      format_valid = read16(content) == WAVE_FORMAT_PCM &&
                     (channels == 1 || channels == 2) &&
                     rate > 0 && rate <= 192000 &&
                     read16(content + 14) == 16 &&
                     block_align == channels * 2 &&
                     read32(content + 8) == rate * block_align;
      if (!format_valid) return false;
    } else if (std::equal(bytes.begin() + offset,
                          bytes.begin() + offset + 4, "data")) {
      data_size = size;
    }
    offset = content + size + (size & 1);
  }
  return offset == bytes.size() && format_valid && data_size > 0 &&
         data_size % block_align == 0;
}

struct AsyncCompletion {
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  bool success = false;
  std::string error_code;
  std::string error_message;
  flutter::EncodableValue value = flutter::EncodableValue(true);
};

std::string Utf8(const std::wstring& value) {
  if (value.empty()) return {};
  const int length = WideCharToMultiByte(CP_UTF8, 0, value.c_str(),
                                         static_cast<int>(value.size()), nullptr,
                                         0, nullptr, nullptr);
  if (length <= 0) return {};
  std::string result(static_cast<size_t>(length), '\0');
  WideCharToMultiByte(CP_UTF8, 0, value.c_str(),
                      static_cast<int>(value.size()), result.data(), length,
                      nullptr, nullptr);
  return result;
}

std::wstring Wide(const std::string& value) {
  if (value.empty()) return {};
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                         value.c_str(),
                                         static_cast<int>(value.size()), nullptr,
                                         0);
  if (length <= 0) return {};
  std::wstring result(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.c_str(),
                      static_cast<int>(value.size()), result.data(), length);
  return result;
}

std::wstring ExecutableDirectory() {
  std::wstring path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, path.data(),
                                          static_cast<DWORD>(path.size()));
  if (length == 0 || static_cast<size_t>(length) >= path.size()) return {};
  path.resize(length);
  const size_t separator = path.find_last_of(L"\\/");
  return separator == std::wstring::npos ? L"" : path.substr(0, separator);
}

std::string RuntimeCoreVersion(const std::wstring& relative_executable,
                               const std::string& marker,
                               bool prepend_v,
                               const std::wstring& core_name,
                               std::wstring* error) {
  const std::wstring executable = ExecutableDirectory() + relative_executable;
  if (GetFileAttributesW(executable.c_str()) == INVALID_FILE_ATTRIBUTES) {
    if (error != nullptr) *error = L"Bundled " + core_name + L" is missing";
    return {};
  }

  SECURITY_ATTRIBUTES security{};
  security.nLength = sizeof(security);
  security.bInheritHandle = TRUE;
  HANDLE read_pipe = nullptr;
  HANDLE write_pipe = nullptr;
  if (!CreatePipe(&read_pipe, &write_pipe, &security, 0) ||
      !SetHandleInformation(read_pipe, HANDLE_FLAG_INHERIT, 0)) {
    if (read_pipe != nullptr) CloseHandle(read_pipe);
    if (write_pipe != nullptr) CloseHandle(write_pipe);
    if (error != nullptr) *error = L"Could not create Core version pipe";
    return {};
  }

  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  startup.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
  startup.wShowWindow = SW_HIDE;
  startup.hStdOutput = write_pipe;
  startup.hStdError = write_pipe;
  PROCESS_INFORMATION process{};
  std::wstring command = L"\"" + executable + L"\" version";
  const BOOL started = CreateProcessW(
      executable.c_str(), command.data(), nullptr, nullptr, TRUE,
      CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT, nullptr,
      ExecutableDirectory().c_str(), &startup, &process);
  CloseHandle(write_pipe);
  if (!started) {
    CloseHandle(read_pipe);
    if (error != nullptr) {
      *error = L"Could not execute the bundled " + core_name;
    }
    return {};
  }

  const DWORD wait = WaitForSingleObject(process.hProcess, 3000);
  if (wait == WAIT_TIMEOUT) TerminateProcess(process.hProcess, 1);
  CloseHandle(process.hThread);
  CloseHandle(process.hProcess);

  std::string output;
  std::array<char, 512> buffer{};
  DWORD bytes_read = 0;
  while (ReadFile(read_pipe, buffer.data(), static_cast<DWORD>(buffer.size()),
                  &bytes_read, nullptr) &&
         bytes_read != 0) {
    output.append(buffer.data(), bytes_read);
  }
  CloseHandle(read_pipe);
  if (wait != WAIT_OBJECT_0) {
    if (error != nullptr) *error = core_name + L" version check timed out";
    return {};
  }

  const size_t marker_offset = output.find(marker);
  if (marker_offset == std::string::npos) {
    if (error != nullptr) *error = core_name + L" returned an unknown version";
    return {};
  }
  const size_t begin = marker_offset + marker.size();
  const size_t end = output.find_first_of(" \t\r\n", begin);
  std::string version = output.substr(begin, end - begin);
  if (prepend_v && !version.empty() && version.front() != 'v') {
    version.insert(0, "v");
  }
  return version;
}

std::string RuntimeXrayVersion(std::wstring* error) {
  return RuntimeCoreVersion(L"\\xray\\xray.exe", "Xray ", true,
                            L"Xray Core", error);
}

std::string RuntimeSingBoxVersion(std::wstring* error) {
  return RuntimeCoreVersion(L"\\sing-box\\sing-box.exe", "sing-box version ",
                            false, L"sing-box", error);
}

const flutter::EncodableValue* Argument(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    const char* key) {
  const auto* arguments =
      std::get_if<flutter::EncodableMap>(call.arguments());
  if (arguments == nullptr) return nullptr;
  const auto found = arguments->find(flutter::EncodableValue(key));
  return found == arguments->end() ? nullptr : &found->second;
}

std::string StringArgument(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    const char* key) {
  const flutter::EncodableValue* value = Argument(call, key);
  const auto* string =
      value == nullptr ? nullptr : std::get_if<std::string>(value);
  return string == nullptr ? "" : *string;
}

int IntegerArgument(const flutter::MethodCall<flutter::EncodableValue>& call,
                    const char* key) {
  const flutter::EncodableValue* value = Argument(call, key);
  if (value == nullptr) return 0;
  if (const auto* number = std::get_if<int32_t>(value)) return *number;
  if (const auto* number = std::get_if<int64_t>(value)) {
    return static_cast<int>(*number);
  }
  return 0;
}

bool BoolArgument(const flutter::MethodCall<flutter::EncodableValue>& call,
                  const char* key) {
  const flutter::EncodableValue* value = Argument(call, key);
  const auto* boolean =
      value == nullptr ? nullptr : std::get_if<bool>(value);
  return boolean != nullptr && *boolean;
}

bool IsProcessElevated() {
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
  TOKEN_ELEVATION elevation{};
  DWORD size = 0;
  const BOOL queried = GetTokenInformation(
      token, TokenElevation, &elevation, sizeof(elevation), &size);
  CloseHandle(token);
  return queried && elevation.TokenIsElevated != 0;
}

std::string ProtectForCurrentUser(const std::string& value,
                                  std::wstring* error) {
  if (value.empty()) {
    if (error != nullptr) *error = L"Protected data must not be empty";
    return {};
  }
  constexpr char kEntropy[] = "niraN.windows.secure-storage.v1";
  DATA_BLOB input{
      static_cast<DWORD>(value.size()),
      reinterpret_cast<BYTE*>(const_cast<char*>(value.data()))};
  DATA_BLOB entropy{
      static_cast<DWORD>(sizeof(kEntropy) - 1),
      reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy))};
  DATA_BLOB output{};
  if (!CryptProtectData(&input, L"niraN protected data", &entropy, nullptr,
                        nullptr, CRYPTPROTECT_UI_FORBIDDEN, &output)) {
    if (error != nullptr) *error = L"Windows data protection failed";
    return {};
  }
  DWORD encoded_size = 0;
  if (!CryptBinaryToStringA(output.pbData, output.cbData,
                            CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF, nullptr,
                            &encoded_size)) {
    LocalFree(output.pbData);
    if (error != nullptr) *error = L"Encoding protected data failed";
    return {};
  }
  std::string encoded(encoded_size, '\0');
  const BOOL encoded_ok = CryptBinaryToStringA(
      output.pbData, output.cbData,
      CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF, encoded.data(),
      &encoded_size);
  LocalFree(output.pbData);
  if (!encoded_ok) {
    if (error != nullptr) *error = L"Encoding protected data failed";
    return {};
  }
  while (!encoded.empty() && encoded.back() == '\0') encoded.pop_back();
  return encoded;
}

std::string UnprotectForCurrentUser(const std::string& value,
                                    std::wstring* error) {
  if (value.empty()) {
    if (error != nullptr) *error = L"Protected data must not be empty";
    return {};
  }
  DWORD decoded_size = 0;
  if (!CryptStringToBinaryA(value.c_str(), static_cast<DWORD>(value.size()),
                            CRYPT_STRING_BASE64, nullptr, &decoded_size,
                            nullptr, nullptr)) {
    if (error != nullptr) *error = L"Protected data is malformed";
    return {};
  }
  std::vector<BYTE> decoded(decoded_size);
  if (!CryptStringToBinaryA(value.c_str(), static_cast<DWORD>(value.size()),
                            CRYPT_STRING_BASE64, decoded.data(), &decoded_size,
                            nullptr, nullptr)) {
    if (error != nullptr) *error = L"Protected data is malformed";
    return {};
  }
  constexpr char kEntropy[] = "niraN.windows.secure-storage.v1";
  DATA_BLOB input{decoded_size, decoded.data()};
  DATA_BLOB entropy{
      static_cast<DWORD>(sizeof(kEntropy) - 1),
      reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy))};
  DATA_BLOB output{};
  if (!CryptUnprotectData(&input, nullptr, &entropy, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &output)) {
    if (error != nullptr) *error = L"Windows data could not be decrypted";
    return {};
  }
  std::string plain(reinterpret_cast<char*>(output.pbData), output.cbData);
  LocalFree(output.pbData);
  return plain;
}

std::wstring RegistryString(HKEY root, const wchar_t* path,
                            const wchar_t* name) {
  DWORD size = 0;
  const LSTATUS measured = RegGetValueW(root, path, name, RRF_RT_REG_SZ,
                                        nullptr, nullptr, &size);
  if (measured != ERROR_SUCCESS || size < sizeof(wchar_t)) return {};
  std::wstring value(size / sizeof(wchar_t), L'\0');
  if (RegGetValueW(root, path, name, RRF_RT_REG_SZ, nullptr, value.data(),
                   &size) != ERROR_SUCCESS) {
    return {};
  }
  while (!value.empty() && value.back() == L'\0') value.pop_back();
  return value;
}

DWORD RegistryDword(HKEY root, const wchar_t* path, const wchar_t* name) {
  DWORD value = 0;
  DWORD size = sizeof(value);
  if (RegGetValueW(root, path, name, RRF_RT_REG_DWORD, nullptr, &value,
                   &size) != ERROR_SUCCESS) {
    return 0;
  }
  return value;
}

std::wstring DeviceName() {
  DWORD size = 0;
  GetComputerNameExW(ComputerNamePhysicalDnsHostname, nullptr, &size);
  if (size != 0) {
    std::wstring value(static_cast<size_t>(size), L'\0');
    if (GetComputerNameExW(ComputerNamePhysicalDnsHostname, value.data(),
                           &size)) {
      value.resize(size);
      return value;
    }
  }
  wchar_t fallback[MAX_COMPUTERNAME_LENGTH + 1]{};
  size = MAX_COMPUTERNAME_LENGTH + 1;
  if (GetComputerNameW(fallback, &size)) return std::wstring(fallback, size);
  return L"Windows PC";
}

std::wstring WindowsUserName() {
  ULONG size = 0;
  GetUserNameExW(NameDisplay, nullptr, &size);
  if (size != 0) {
    std::wstring value(static_cast<size_t>(size), L'\0');
    if (GetUserNameExW(NameDisplay, value.data(), &size)) {
      while (!value.empty() && value.back() == L'\0') value.pop_back();
      if (!value.empty()) return value;
    }
  }
  wchar_t fallback[UNLEN + 1]{};
  DWORD fallback_size = UNLEN + 1;
  if (GetUserNameW(fallback, &fallback_size) && fallback_size > 0) {
    return std::wstring(fallback, fallback_size - 1);
  }
  return L"Unknown user";
}

std::wstring WindowsVersion() {
  constexpr wchar_t kWindowsPath[] =
      L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion";
  std::wstring product =
      RegistryString(HKEY_LOCAL_MACHINE, kWindowsPath, L"ProductName");
  const std::wstring display =
      RegistryString(HKEY_LOCAL_MACHINE, kWindowsPath, L"DisplayVersion");
  const std::wstring build =
      RegistryString(HKEY_LOCAL_MACHINE, kWindowsPath, L"CurrentBuildNumber");
  const DWORD revision =
      RegistryDword(HKEY_LOCAL_MACHINE, kWindowsPath, L"UBR");
  const unsigned long build_number =
      build.empty() ? 0 : std::wcstoul(build.c_str(), nullptr, 10);
  if (product.find(L"Windows Server") == std::wstring::npos) {
    const wchar_t* detected =
        build_number >= 22000 ? L"Windows 11" : L"Windows 10";
    const size_t edition_separator = product.find(L' ', 8);
    const std::wstring edition = edition_separator == std::wstring::npos
                                     ? L""
                                     : product.substr(edition_separator);
    product = detected + edition;
  }
  std::wostringstream value;
  value << (product.empty() ? L"Windows" : product);
  if (!display.empty()) value << L" " << display;
  if (!build.empty()) {
    value << L" (build " << build;
    if (revision != 0) value << L"." << revision;
    value << L")";
  }
  return value.str();
}

std::pair<std::string, std::string> WindowsPublisherSystemIdentity() {
  try {
    const auto info =
        winrt::Windows::System::Profile::SystemIdentification::
            GetSystemIdForPublisher();
    if (!info || !info.Id()) return {};
    const auto encoded =
        winrt::Windows::Security::Cryptography::CryptographicBuffer::
            EncodeToHexString(info.Id());
    std::string source = "unknown";
    switch (info.Source()) {
      case winrt::Windows::System::Profile::SystemIdentificationSource::Tpm:
        source = "tpm";
        break;
      case winrt::Windows::System::Profile::SystemIdentificationSource::Uefi:
        source = "uefi";
        break;
      case winrt::Windows::System::Profile::SystemIdentificationSource::Registry:
        source = "registry";
        break;
      default:
        break;
    }
    return {Utf8(std::wstring(encoded.c_str(), encoded.size())), source};
  } catch (const winrt::hresult_error&) {
    return {};
  }
}

}  // namespace

WindowsBackendBridge::WindowsBackendBridge(flutter::BinaryMessenger* messenger,
                                           HWND window)
    : window_(window),
      feedback_audio_([](const FeedbackAudioQueue::Wave& wave) {
        PlaySoundW(reinterpret_cast<LPCWSTR>(wave.data()), nullptr,
                   SND_MEMORY | SND_SYNC | SND_NODEFAULT);
      }) {
  TraceNativeStartup("proxy_recovery_started");
  if (proxy_.IsManaged()) {
    startup_proxy_recovered_ = proxy_.RecoverStale(&startup_proxy_error_);
  }
  TraceNativeStartup("proxy_recovery_finished");
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "dev.niran.windows/host",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleMethodCall(call, std::move(result));
      });
}

WindowsBackendBridge::~WindowsBackendBridge() {
  Shutdown();
  if (channel_) channel_->SetMethodCallHandler(nullptr);
}

void WindowsBackendBridge::Shutdown() {
  std::scoped_lock lock(shutdown_mutex_);
  if (shutdown_) return;
  feedback_audio_.Close();
  for (auto& worker : workers_) {
    if (worker.joinable()) worker.join();
  }
  workers_.clear();
  std::wstring ignored;
  proxy_.Disable(&ignored);
  speedtests_.clear();
  singbox_tun_.Stop(&ignored);

  xray_.Stop(&ignored);
  singbox_proxy_.Stop(&ignored);
  shutdown_ = true;
}

void WindowsBackendBridge::RunProcessOperation(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result,
    std::string error_code,
    std::function<bool(std::wstring*)> operation) {
  workers_.emplace_back(
      [window = window_, result = std::move(result),
       error_code = std::move(error_code),
       operation = std::move(operation)]() mutable {
        std::wstring error;
        auto* completion = new AsyncCompletion{
            std::move(result), operation(&error), std::move(error_code),
            Utf8(error)};
        if (!PostMessageW(window, kAsyncCompletionMessage, 0,
                          reinterpret_cast<LPARAM>(completion))) {
          delete completion;
        }
      });
}

bool WindowsBackendBridge::HandleAsyncCompletion(LPARAM lparam) {
  auto* completion = reinterpret_cast<AsyncCompletion*>(lparam);
  if (completion == nullptr) return false;
  std::unique_ptr<AsyncCompletion> owned(completion);
  if (owned->success) {
    owned->result->Success(owned->value);
  } else {
    owned->result->Error(owned->error_code, owned->error_message);
  }
  return true;
}

void WindowsBackendBridge::RequestTrayAction(const std::string& action) {
  if (!channel_) return;
  channel_->InvokeMethod(
      "trayAction", std::make_unique<flutter::EncodableValue>(action));
}

bool WindowsBackendBridge::IsCoreRunning() { return xray_.IsRunning() || singbox_proxy_.IsRunning(); }

bool WindowsBackendBridge::IsTunRunning() {
  return xray_.IsRunning(/*require_tun=*/true) || singbox_tun_.IsRunning();
}

SystemProxyState WindowsBackendBridge::ProxyState() {
  SystemProxyState state = SystemProxyState::kOther;
  std::wstring ignored;
  proxy_.QueryState(local_http_port_, &state, &ignored);
  return state;
}

void WindowsBackendBridge::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "showDesktopFeedback") {
    bool shown = false;
    bool played = false;
    if (BoolArgument(call, "notification")) {
      NOTIFYICONDATAW notice{};
      notice.cbSize = sizeof(notice);
      notice.hWnd = window_;
      notice.uID = 1;
      notice.uFlags = NIF_INFO | NIF_REALTIME;
      notice.dwInfoFlags = NIIF_INFO | NIIF_NOSOUND | NIIF_RESPECT_QUIET_TIME;
      wcscpy_s(notice.szInfoTitle, L"niraN");
      const auto message = Wide(StringArgument(call, "message"));
      wcsncpy_s(notice.szInfo, message.c_str(), _TRUNCATE);
      shown = Shell_NotifyIconW(NIM_MODIFY, &notice) != FALSE;
    }
    if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
      const auto entry = args->find(flutter::EncodableValue("sound"));
      if (entry != args->end()) {
        const auto* bytes = std::get_if<std::vector<uint8_t>>(&entry->second);
        if (bytes == nullptr || !IsFeedbackWave(*bytes)) {
          result->Error("invalid_audio", "Feedback must be a valid short PCM WAV");
          return;
        }
        // WinMM may wait on AudioClientRpc even when SND_ASYNC is requested.
        // Return as soon as this optional sound has been queued.
        played = feedback_audio_.Enqueue(*bytes);
        if (!played) {
          result->Error("audio_unavailable", "Windows could not start feedback playback");
          return;
        }
      }
    }
    result->Success(flutter::EncodableValue(shown || played));
    return;
  }
  if (method == "getNetworkState") {
    // Read cached Windows connectivity off the platform thread. It is evidence,
    // never permission to block an otherwise valid HTTPS request.
    workers_.emplace_back([window = window_, result = std::move(result)]() mutable {
      auto completion = std::make_unique<AsyncCompletion>();
      completion->result = std::move(result);
      completion->error_code = "network_state";
      completion->error_message = "Windows connectivity is unavailable";
      const HRESULT apartment = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
      if (SUCCEEDED(apartment)) {
        INetworkListManager* manager = nullptr;
        if (SUCCEEDED(CoCreateInstance(__uuidof(NetworkListManager), nullptr,
            CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&manager)))) {
          VARIANT_BOOL connected = VARIANT_FALSE, internet = VARIANT_FALSE;
          const HRESULT local_result = manager->get_IsConnected(&connected);
          const HRESULT internet_result = manager->get_IsConnectedToInternet(&internet);
          if (SUCCEEDED(local_result) && SUCCEEDED(internet_result)) {
            flutter::EncodableMap values;
            values[flutter::EncodableValue("connected")] = flutter::EncodableValue(connected != VARIANT_FALSE);
            values[flutter::EncodableValue("internet")] = flutter::EncodableValue(internet != VARIANT_FALSE);
            AddAetherNetworkState(values);
            completion->value = flutter::EncodableValue(values);
            completion->success = true;
          }
          manager->Release();
        }
        CoUninitialize();
      }
      if (PostMessageW(window, kAsyncCompletionMessage, 0,
          reinterpret_cast<LPARAM>(completion.get()))) completion.release();
    });
    return;
  }
  if (method == "getBuildConfig") {
    flutter::EncodableMap values;
    values[flutter::EncodableValue("telegramUrl")] =
        flutter::EncodableValue(Utf8(private_config::kTelegramUrl));
    values[flutter::EncodableValue("telegramContact")] =
        flutter::EncodableValue(Utf8(private_config::kTelegramContact));
    values[flutter::EncodableValue("appVersion")] =
        flutter::EncodableValue(FLUTTER_VERSION);
    values[flutter::EncodableValue("expectedCoreVersion")] =
        flutter::EncodableValue(Utf8(private_config::kXrayVersion));
    values[flutter::EncodableValue("expectedSingBoxVersion")] =
        flutter::EncodableValue(Utf8(private_config::kSingBoxVersion));
    result->Success(flutter::EncodableValue(values));
    return;
  }
  if (method == "getDeviceRegistrationInfo") {
    TraceNativeStartup("device_identity_started");
    const auto [system_id, system_id_source] =
        WindowsPublisherSystemIdentity();
    flutter::EncodableMap values;
    values[flutter::EncodableValue("deviceName")] =
        flutter::EncodableValue(Utf8(DeviceName()));
    values[flutter::EncodableValue("windowsUsername")] =
        flutter::EncodableValue(Utf8(WindowsUserName()));
    values[flutter::EncodableValue("windowsVersion")] =
        flutter::EncodableValue(Utf8(WindowsVersion()));
    values[flutter::EncodableValue("appVersion")] =
        flutter::EncodableValue(FLUTTER_VERSION);
    values[flutter::EncodableValue("systemId")] =
        flutter::EncodableValue(system_id);
    values[flutter::EncodableValue("systemIdSource")] =
        flutter::EncodableValue(system_id_source);
    TraceNativeStartup("device_identity_finished");
    result->Success(flutter::EncodableValue(values));
    return;
  }
  if (method == "protectData") {
    std::wstring error;
    const std::string protected_value =
        ProtectForCurrentUser(StringArgument(call, "value"), &error);
    if (protected_value.empty()) {
      result->Error("data_protection", Utf8(error));
    } else {
      result->Success(flutter::EncodableValue(protected_value));
    }
    return;
  }
  if (method == "unprotectData") {
    std::wstring error;
    const std::string plain =
        UnprotectForCurrentUser(StringArgument(call, "value"), &error);
    if (plain.empty()) {
      result->Error("data_protection", Utf8(error));
    } else {
      result->Success(flutter::EncodableValue(plain));
    }
    return;
  }
  if (method == "resetWindowBounds") {
    const HMONITOR monitor = MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
    MONITORINFO info = {sizeof(info)};
    if (!GetMonitorInfoW(monitor, &info)) {
      result->Error("window_bounds", "Window work area unavailable");
      return;
    }
    const auto limits = GetWindowSizeLimits(window_, monitor);
    const UINT dpi = std::max<UINT>(96, GetDpiForWindow(window_));
    const auto bounds = CalculateWindowBounds(
        info.rcWork.left + (limits.work_width - MulDiv(1180, dpi, 96)) / 2,
        info.rcWork.top + (limits.work_height - MulDiv(760, dpi, 96)) / 2,
        MulDiv(1180, dpi, 96), MulDiv(760, dpi, 96),
        info.rcWork.left, info.rcWork.top, limits);
    if (IsZoomed(window_)) ShowWindow(window_, SW_RESTORE);
    if (!SetWindowPos(window_, nullptr, bounds.x, bounds.y, bounds.width, bounds.height,
                      SWP_NOZORDER | SWP_NOACTIVATE)) {
      result->Error("window_bounds", "Window could not be restored");
      return;
    }
    SendMessageW(window_, WM_EXITSIZEMOVE, 0, 0);
    result->Success();
    return;
  }
  if (method == "exitApplication" || method == "restartApplication") {
    const WPARAM restart = method != "restartApplication"
                               ? 0
                               : BoolArgument(call, "asAdministrator") ? 2 : 1;
    if (PostMessageW(window_, kExitApplicationMessage, restart, 0)) {
      result->Success();
    } else {
      result->Error("exit_dispatch", "Windows could not queue application shutdown");
    }
    return;
  }
  if (method == "validateTunPrerequisites") {
    if (!IsProcessElevated()) {
      result->Error(
          "tun_privilege",
          "TUN mode requires administrator privileges. Restart niraN as administrator.");
      return;
    }
    if (GetFileAttributesW(
            (ExecutableDirectory() + L"\\xray\\wintun.dll").c_str()) ==
        INVALID_FILE_ATTRIBUTES) {
      result->Error("tun_driver", "Bundled wintun.dll is missing");
      return;
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "validateTunFrontendPrerequisites") {
    if (!IsProcessElevated()) {
      result->Error(
          "tun_privilege",
          "TUN mode requires administrator privileges. Restart niraN as administrator.");
      return;
    }
    if (GetFileAttributesW(
            (ExecutableDirectory() + L"\\sing-box\\sing-box.exe").c_str()) ==
            INVALID_FILE_ATTRIBUTES ||
        GetFileAttributesW(
            (ExecutableDirectory() + L"\\sing-box\\libcronet.dll").c_str()) ==
            INVALID_FILE_ATTRIBUTES) {
      result->Error("tun_driver", "Bundled sing-box TUN frontend is missing");
      return;
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "startXray") {
    const std::wstring config = Wide(StringArgument(call, "configPath"));
    const std::wstring executable = ExecutableDirectory() + L"\\xray\\xray.exe";
    const bool tun_mode = BoolArgument(call, "tunMode");
    if (config.empty()) {
      result->Error("invalid_config", "Generated Xray config path is invalid");
      return;
    }
    if (tun_mode && !IsProcessElevated()) {
      result->Error(
          "tun_privilege",
          "TUN mode requires administrator privileges. Restart niraN as administrator.");
      return;
    }
    if (tun_mode &&
        GetFileAttributesW((ExecutableDirectory() + L"\\xray\\wintun.dll").c_str()) ==
            INVALID_FILE_ATTRIBUTES) {
      result->Error("tun_driver", "Bundled wintun.dll is missing");
      return;
    }
    RunProcessOperation(
        std::move(result), "xray_start",
        [this, executable, config, tun_mode](std::wstring* error) {
          return xray_.Start(executable, config, error, L"Xray", tun_mode);
        });
    return;
  }
  if (method == "stopXray") {
    RunProcessOperation(std::move(result), "xray_stop",
                        [this](std::wstring* error) {
                          const bool stopped = xray_.Stop(error);
                          return stopped;
                        });
    return;
  }
  // Proxy-only sing-box. No TUN inbound, route setup or elevation here.
  // The existing startTunFrontend handler and its admin check stay unchanged.
  if (method == "startSingBox") {
    const std::wstring config = Wide(StringArgument(call, "configPath"));
    const std::wstring executable = ExecutableDirectory() + L"\\sing-box\\sing-box.exe";
    if (config.empty()) {
      result->Error("invalid_config", "Generated sing-box proxy config path is invalid");
      return;
    }
    RunProcessOperation(std::move(result), "singbox_start",
      [this, executable, config](std::wstring* error) {
        return singbox_proxy_.Start(executable, config, error, L"sing-box");
      });
    return;
  }
  if (method == "stopSingBox") {
    RunProcessOperation(std::move(result), "singbox_stop", [this](std::wstring* error) {
      return singbox_proxy_.Stop(error);
    });
    return;
  }
  if (method == "getSingBoxStatus") {
    const bool running = singbox_proxy_.IsRunning();
    flutter::EncodableMap status;
    status[flutter::EncodableValue("running")] = flutter::EncodableValue(running);
    status[flutter::EncodableValue("exitCode")] = running ? flutter::EncodableValue() : flutter::EncodableValue(static_cast<int64_t>(static_cast<int32_t>(singbox_proxy_.ExitCode())));
    result->Success(flutter::EncodableValue(status));
    return;
  }
  if (method == "drainSingBoxLogs") {
    flutter::EncodableList lines;
    for (std::string& line : singbox_proxy_.DrainLogs()) lines.emplace_back(std::move(line));
    result->Success(flutter::EncodableValue(lines));
    return;
  }
  if (method == "startTunFrontend") {
    const std::wstring config = Wide(StringArgument(call, "configPath"));
    const std::wstring executable =
        ExecutableDirectory() + L"\\sing-box\\sing-box.exe";
    if (config.empty()) {
      result->Error("invalid_config", "Generated sing-box TUN config path is invalid");
      return;
    }
    if (!IsProcessElevated()) {
      result->Error(
          "tun_privilege",
          "TUN mode requires administrator privileges. Restart niraN as administrator.");
      return;
    }
    RunProcessOperation(
        std::move(result), "tun_startup",
        [this, executable, config](std::wstring* error) {
          return singbox_tun_.Start(executable, config, error, L"sing-box");
        });
    return;
  }
  if (method == "stopTunFrontend") {
    RunProcessOperation(std::move(result), "tun_stop",
                        [this](std::wstring* error) {
                          return singbox_tun_.Stop(error);
                        });
    return;
  }
  if (method == "getTunFrontendStatus") {
    const bool running = singbox_tun_.IsRunning();
    flutter::EncodableMap status;
    status[flutter::EncodableValue("running")] =
        flutter::EncodableValue(running);
    status[flutter::EncodableValue("exitCode")] = running
        ? flutter::EncodableValue()
        : flutter::EncodableValue(static_cast<int64_t>(
              static_cast<int32_t>(singbox_tun_.ExitCode())));
    result->Success(flutter::EncodableValue(status));
    return;
  }
  if (method == "drainTunFrontendLogs") {
    flutter::EncodableList lines;
    for (std::string& line : singbox_tun_.DrainLogs()) {
      lines.emplace_back(std::move(line));
    }
    result->Success(flutter::EncodableValue(lines));
    return;
  }
  if (method == "startSpeedtestXray" || method == "startSpeedtestSingBox") {
    const std::wstring config = Wide(StringArgument(call, "configPath"));
    const bool singbox = method == "startSpeedtestSingBox";
    const std::wstring executable = ExecutableDirectory() + (singbox ? L"\\sing-box\\sing-box.exe" : L"\\xray\\xray.exe");
    if (config.empty()) {
      result->Error("invalid_config", "Speed-test config path is invalid");
      return;
    }
    const auto manager = std::make_shared<XrayProcessManager>();
    if (!speedtests_.emplace(config, manager).second) {
      result->Error("duplicate_speedtest", "Speed test is already running");
      return;
    }
    RunProcessOperation(
        std::move(result), "xray_speedtest_start",
        [manager, executable, config, singbox](std::wstring* error) {
          return manager->Start(executable, config, error, singbox ? L"sing-box" : L"Xray");
        });
    return;
  }
  if (method == "stopSpeedtestXray") {
    const auto config = Wide(StringArgument(call, "configPath"));
    decltype(speedtests_) stopped;
    if (config.empty()) {
      stopped.swap(speedtests_);
    } else {
      auto probe = speedtests_.extract(config);
      if (!probe.empty()) stopped.insert(std::move(probe));
    }
    RunProcessOperation(
        std::move(result), "xray_speedtest_stop",
        [stopped = std::move(stopped)](std::wstring* error) {
          bool success = true;
          for (const auto& entry : stopped) {
            if (!entry.second->Stop(error)) success = false;
          }
          return success;
        });
    return;
  }
  if (method == "getXrayStatus") {
    const bool running = xray_.IsRunning();
    flutter::EncodableMap status;
    status[flutter::EncodableValue("running")] =
        flutter::EncodableValue(running);
    status[flutter::EncodableValue("exitCode")] = running
        ? flutter::EncodableValue()
        : flutter::EncodableValue(
              static_cast<int64_t>(static_cast<int32_t>(xray_.ExitCode())));
    result->Success(flutter::EncodableValue(status));
    return;
  }
  if (method == "drainXrayLogs") {
    flutter::EncodableList lines;
    for (std::string& line : xray_.DrainLogs()) {
      lines.emplace_back(std::move(line));
    }
    result->Success(flutter::EncodableValue(lines));
    return;
  }
  if (method == "getXrayVersion") {
    std::wstring error;
    const std::string version = RuntimeXrayVersion(&error);
    if (version.empty()) {
      result->Error("core_version", Utf8(error));
      return;
    }
    result->Success(flutter::EncodableValue(version));
    return;
  }
  if (method == "getSingBoxVersion") {
    std::wstring error;
    const std::string version = RuntimeSingBoxVersion(&error);
    if (version.empty()) {
      result->Error("tun_version", Utf8(error));
      return;
    }
    result->Success(flutter::EncodableValue(version));
    return;
  }
  if (method == "enableSystemProxy") {
    const int port = IntegerArgument(call, "httpPort");
    if (port < 1 || port > 65535) {
      result->Error("proxy", "The System Proxy port is invalid");
      return;
    }
    local_http_port_ = static_cast<unsigned short>(port);
    std::wstring error;
    if (!proxy_.Enable(static_cast<unsigned short>(port), &error)) {
      result->Error("proxy", Utf8(error));
      return;
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "disableSystemProxy") {
    std::wstring error;
    if (!proxy_.Disable(&error)) {
      result->Error("proxy_restore", Utf8(error));
      return;
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "clearSystemProxy") {
    std::wstring error;
    if (!proxy_.Clear(&error)) {
      result->Error("proxy_clear", Utf8(error));
      return;
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "getSystemProxyState") {
    const int port = IntegerArgument(call, "httpPort");
    if (port < 1 || port > 65535) {
      result->Error("proxy", "The System Proxy port is invalid");
      return;
    }
    local_http_port_ = static_cast<unsigned short>(port);
    SystemProxyState state = SystemProxyState::kOther;
    std::wstring error;
    if (!proxy_.QueryState(static_cast<unsigned short>(port), &state, &error)) {
      result->Error("proxy_query", Utf8(error));
      return;
    }
    const char* value = state == SystemProxyState::kNiran
                            ? "niran"
                            : state == SystemProxyState::kClear ? "clear"
                                                               : "other";
    result->Success(flutter::EncodableValue(value));
    return;
  }
  if (method == "recoverSystemProxy") {
    if (!startup_proxy_error_.empty()) {
      result->Error("proxy_recovery", Utf8(startup_proxy_error_));
      startup_proxy_error_.clear();
      return;
    }
    if (startup_proxy_recovered_) {
      startup_proxy_recovered_ = false;
      result->Success(flutter::EncodableValue(true));
      return;
    }
    const bool was_managed = proxy_.IsManaged();
    std::wstring error;
    if (was_managed && !proxy_.RecoverStale(&error)) {
      result->Error("proxy_recovery", Utf8(error));
      return;
    }
    result->Success(flutter::EncodableValue(was_managed));
    return;
  }
  if (method == "openExternalUrl") {
    const std::wstring url = Wide(StringArgument(call, "url"));
    if (url.empty()) {
      result->Error("invalid_url", "The URL is invalid");
      return;
    }
    const HINSTANCE opened = ShellExecuteW(nullptr, L"open", url.c_str(),
                                           nullptr, nullptr, SW_SHOWNORMAL);
    if (reinterpret_cast<INT_PTR>(opened) <= 32) {
      result->Error("unavailable", "Windows could not open this link");
      return;
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  result->NotImplemented();
}

}  // namespace niran
