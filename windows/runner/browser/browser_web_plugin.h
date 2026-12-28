#pragma once

// Fork: native WebView2 tabs for the in-app browser. Hosted like the YouTube
// player and the mpv video: child windows of the Flutter view, laid out under
// the Flutter toolbar. Unlike the YouTube host these windows take mouse and
// keyboard input, since the page itself is what the user works with.
//
// One WebView2 environment with its own profile folder (separate from the
// YouTube sign-in), one controller per tab. Only the visible tab is shown;
// the Dart side suspends the others after a while.

#include <flutter/encodable_value.h>
#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <wrl.h>

#include <functional>
#include <map>
#include <optional>
#include <set>
#include <memory>
#include <string>
#include <vector>

#include "WebView2.h"
#include "plezy_adblock.h"

void BrowserWebPluginRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef registrar);

namespace browser_web {

struct BrowserTab {
  int id = 0;
  HWND host = nullptr;
  Microsoft::WRL::ComPtr<ICoreWebView2Controller> controller;
  Microsoft::WRL::ComPtr<ICoreWebView2> webview;
  std::vector<std::pair<int, EventRegistrationToken>> tokens;
  EventRegistrationToken accelerator_token{};
  EventRegistrationToken focus_token{};
  // A window region with holes where Flutter popups lie over the page.
  bool has_region = false;
  // Hosts the user chose to open over plain http (no https upgrade).
  std::vector<std::wstring> http_hosts;
  // Last layout applied, so unchanged layouts don't touch the windows again.
  RECT placed{0, 0, 0, 0};
  bool shown = false;
  bool placed_once = false;
  // Fork: navigated by the app (the first page must not override it).
  bool navigated = false;
  // When this tab last opened a pop-up (GetTickCount64), for the tab-under check.
  ULONGLONG popup_at = 0;
  // The link the user last clicked in the top page, reported by kLinkScript.
  std::wstring last_link;
  ULONGLONG link_at = 0;
  bool in_private = false;
  // A private tab in the profile extensions run in (see PreparePrivate).
  bool own_profile = false;
  // Ad blocking: the page the tab shows (UTF-8), requests blocked on it, its
  // per-page script, generic hiding exceptions, hosts let through once.
  std::string page_url;
  std::wstring pending_nav;
  int blocked = 0;
  // Requests checked on the page and the time that took, for the log.
  int checked = 0;
  LONGLONG check_ticks = 0;
  ULONGLONG blocked_report = 0;
  std::wstring page_script_id;
  // The registered script's text, kept while it stays the same (same site),
  // and whether its registration is still underway.
  std::wstring page_script_text;
  bool page_script_pending = false;
  int page_script_generation = 0;
  std::string cosmetic_exceptions = "[]";
  bool generichide = false;
  std::vector<std::wstring> allowed_hosts;
  // Id of the installed dark mode script, to remove it again.
  std::wstring dark_script_id;
  // Fork: the last video stream the page (or one of its frames) loaded, for
  // "Play in app player". The first manifest (HLS/DASH) is kept.
  std::wstring media_url;
  bool media_is_manifest = false;
  // Fork: every stream or file reported for this page (each once).
  std::set<std::wstring> media_seen;
};

class BrowserWebPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  explicit BrowserWebPlugin(flutter::PluginRegistrarWindows* registrar);
  ~BrowserWebPlugin() override;

  BrowserWebPlugin(const BrowserWebPlugin&) = delete;
  BrowserWebPlugin& operator=(const BrowserWebPlugin&) = delete;

 private:
  using Result = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  void HandleMethodCall(const flutter::MethodCall<flutter::EncodableValue>& call, Result result);
  void Initialize(const flutter::EncodableMap& args, Result result);
  void CreateTab(int id, const std::wstring& url, bool in_private, bool with_extensions, Result result);
  void ApplyTracking(BrowserTab& tab);
  void WatchDownload(int request);
  void SendDownload(int request, const char* state);
  void CloseTab(int id);
  void DisposeAll();
  void ApplyLayout();
  void ApplyRegion(BrowserTab& tab);
  BrowserTab* Find(int id);
  void Send(int tab, const std::string& type, const flutter::EncodableMap& data = {});
  void SendState(BrowserTab& tab);
  void Wire(BrowserTab& tab);
  void OpenPopup(int id, const std::wstring& uri, bool allowed);
  void SendFavicon(int id);
  void ApplyBackground(BrowserTab& tab, const std::wstring& uri);
  // Fork: [then] runs once the script is registered (the first page of a
  // new tab waits for it, or it loaded without dark mode).
  void InstallDarkScript(BrowserTab& tab, std::function<void()> then = nullptr);

  // Fork: browser extensions (unpacked folders) on the shared profile.
  using ProfileAction = std::function<void(ICoreWebView2Profile7*)>;
  void WithProfile(ProfileAction action, std::function<void(const std::string&)> fail);
  void HandleExtensionCall(const std::string& method, const flutter::EncodableMap& args, Result result);
  // Fork: marks a finished download as coming from the internet (Windows
  // SmartScreen then checks it before it runs).
  static void MarkOfTheWeb(ICoreWebView2DownloadOperation* operation);

  // Ad blocking (adblock-rust via windows/runner/adblock).
  bool AdblockActive(const std::string& page_url) const;
  void OnAdblockLoaded(int generation, PlezyAdblock* engine, ULONGLONG started);
  void PreparePage(BrowserTab& tab, const std::wstring& uri);
  void OnResourceRequested(int id, ICoreWebView2WebResourceRequestedEventArgs* args);
  void NoteMedia(BrowserTab& tab, const std::wstring& uri, ICoreWebView2WebResourceRequest* request);
  void OnResponseReceived(int id, ICoreWebView2WebResourceResponseReceivedEventArgs* args);
  void ReportMedia(BrowserTab& tab, const std::wstring& uri, ICoreWebView2WebResourceRequest* request, bool manifest);
  void ReportBlocked(BrowserTab& tab, bool force);

  flutter::PluginRegistrarWindows* registrar_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> method_channel_;
  std::unique_ptr<flutter::EventChannel<flutter::EncodableValue>> event_channel_;
  std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> event_sink_;

  Microsoft::WRL::ComPtr<ICoreWebView2Environment> environment_;
  bool initializing_ = false;
  std::vector<Result> pending_inits_;
  std::map<int, std::unique_ptr<BrowserTab>> tabs_;
  // Fork: a hidden view that gives the extension calls a profile when no
  // tab is open.
  HWND helper_host_ = nullptr;
  Microsoft::WRL::ComPtr<ICoreWebView2Controller> helper_controller_;
  bool helper_starting_ = false;
  // Fork: an extension's popup window (Proton Pass and the like), shown
  // under the extensions button.
  HWND popup_host_ = nullptr;
  Microsoft::WRL::ComPtr<ICoreWebView2Controller> popup_controller_;
  int popup_generation_ = 0;
  // Fork: private tabs with extensions. InPrivate can't run them (there is
  // no way to allow it), so these tabs use a profile of their own that is
  // cleared before the first and after the last of them.
  struct PrivateExtension {
    std::string id;
    std::wstring folder;  // Empty: not allowed (any more).
    bool enabled = true;
    // Already installed there from this very folder: left running, so that a
    // VPN covers the first page too.
    bool current = false;
    bool present = false;
  };
  std::vector<PrivateExtension> private_extensions_;
  bool private_ready_ = false;
  bool private_busy_ = false;
  // Counts preparing and clearing, so a late answer to an earlier one is
  // told apart.
  int private_run_ = 0;
  bool disposing_ = false;
  // Views waiting for the profile, with what to do then.
  std::vector<std::pair<Microsoft::WRL::ComPtr<ICoreWebView2>, std::function<void()>>> private_waiters_;
  // The last private tab (or a hidden view), kept while its profile is
  // cleared.
  HWND wiping_host_ = nullptr;
  Microsoft::WRL::ComPtr<ICoreWebView2Controller> wiping_controller_;
  void PreparePrivate(ICoreWebView2* webview, std::function<void()> then);
  void PreparePrivateNow();
  void InstallPrivateExtensions(Microsoft::WRL::ComPtr<ICoreWebView2Profile7> profile, int run);
  void PrivateReady(bool ok, int run);
  void RemoveDisallowed(Microsoft::WRL::ComPtr<ICoreWebView2Profile7> profile, std::function<void()> then);
  void WipePrivate(HWND host, Microsoft::WRL::ComPtr<ICoreWebView2Controller> controller);
  void WipeNow(int run);
  void WipeDone(int run, bool ok);
  void ClearPrivate();
  void EndWipe();
  // [allowed]: the user lets the extension run in private tabs.
  void OpenExtensionPopup(const std::wstring& url, bool in_private, bool allowed, Result result);
  void PlaceExtensionPopup(RECT rect);
  void CloseExtensionPopup();
  std::vector<std::pair<ProfileAction, std::function<void(const std::string&)>>> profile_waiters_;
  int active_ = 0;
  bool visible_ = false;
  bool https_upgrade_ = true;
  // Sites (registrable domains) the user allowed to open pop-ups.
  std::vector<std::wstring> popup_sites_;
  // Tracking prevention: 0 off, 1 basic, 2 balanced, 3 strict.
  int tracking_level_ = 2;

  PlezyAdblock* adblock_ = nullptr;
  bool adblock_enabled_ = true;
  int adblock_generation_ = 0;
  // Sites (registrable domains) the user turned blocking off for.
  std::vector<std::wstring> adblock_off_sites_;
  std::optional<int> window_proc_id_;
  UINT adblock_message_ = 0;
  // Dark mode for websites (Dark Reader), run in every new page; empty = off.
  std::wstring dark_script_;
  // Sites that stay light in dark mode (without "www.").
  std::vector<std::wstring> dark_excluded_;
  int dark_generation_ = 0;

  // Downloads the user allowed, by request id, until they finish.
  struct Download {
    int tab = 0;
    Microsoft::WRL::ComPtr<ICoreWebView2DownloadOperation> operation;
    ULONGLONG last_report = 0;
  };
  std::map<int, Download> downloads_;
  std::map<int, Microsoft::WRL::ComPtr<ICoreWebView2DownloadOperation>> pending_downloads_;
  std::map<int, int> pending_download_tabs_;
  RECT rect_{0, 0, 0, 0};
  // Flutter popups over the page, in the same coordinates as rect_. The page
  // gets holes there, so the popups take the clicks and the page stays live.
  struct Cutout {
    RECT rect;
    int radius;
  };
  std::vector<Cutout> cutouts_;
  int generation_ = 0;

  // Permission and download requests waiting for the Dart side's answer.
  int next_request_ = 1;
  std::map<int, Microsoft::WRL::ComPtr<ICoreWebView2Deferral>> deferrals_;
  // Fork: the tab each open permission/download question belongs to, so
  // closing a tab answers its questions before its WebView goes away.
  std::map<int, int> request_tabs_;
  std::map<int, Microsoft::WRL::ComPtr<ICoreWebView2PermissionRequestedEventArgs>> permission_args_;
  // Fork: right-click menus shown by Flutter; answered with a command or none.
  std::map<int, Microsoft::WRL::ComPtr<ICoreWebView2ContextMenuRequestedEventArgs>> context_args_;
  std::map<int, Microsoft::WRL::ComPtr<ICoreWebView2DownloadStartingEventArgs>> download_args_;
};

}  // namespace browser_web
