/// Fork: "Copy clean link": [url] without what only serves tracking.
///
/// Known tracking parameters are taken out of the address (everywhere, and a
/// few more on sites that use names of their own), and links that lead
/// through a redirect of Google, Facebook or Instagram become the page they lead to.
/// Everything else keeps its exact spelling, so the link still works. Text
/// that is no web address comes back unchanged.
String cleanUrl(String url) {
  var text = url.trim();
  for (var hop = 0; hop < 3; hop++) {
    final target = _redirectTarget(text);
    if (target == null) break;
    text = target;
  }
  final uri = Uri.tryParse(text);
  if (uri == null || !isWebUrl(text)) return url;
  final host = uri.host.toLowerCase();
  final site = _sites.where((s) => s.host.hasMatch(host)).toList();
  bool tracks(String pair) {
    final equals = pair.indexOf('=');
    final raw = equals < 0 ? pair : pair.substring(0, equals);
    String key;
    try {
      key = Uri.decodeQueryComponent(raw).toLowerCase();
    } catch (_) {
      return false;
    }
    return _everywhere.hasMatch(key) || site.any((s) => s.parameters.hasMatch(key));
  }

  // Taken apart by hand: Uri would respell the parts that stay.
  final hash = text.indexOf('#');
  var fragment = hash < 0 ? '' : text.substring(hash + 1);
  final beforeHash = hash < 0 ? text : text.substring(0, hash);
  final mark = beforeHash.indexOf('?');
  var path = mark < 0 ? beforeHash : beforeHash.substring(0, mark);
  final query = mark < 0
      ? ''
      : beforeHash.substring(mark + 1).split('&').where((p) => p.isNotEmpty && !tracks(p)).join('&');
  // Some links carry their campaign behind the "#".
  if (fragment.contains('=') && fragment.split('&').every(tracks)) fragment = '';
  // Amazon also puts it into the path (/dp/B0…/ref=sr_1_1).
  if (_amazon.hasMatch(host)) path = path.replaceFirst(RegExp(r'/ref=[^/]*$'), '');
  return [path, if (query.isNotEmpty) '?$query', if (fragment.isNotEmpty) '#$fragment'].join();
}

/// Whether [text] is a full http(s) address.
bool isWebUrl(String text) {
  final uri = Uri.tryParse(text.trim());
  return uri != null && (uri.isScheme('http') || uri.isScheme('https')) && uri.host.isNotEmpty;
}

String? _redirectTarget(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  final host = uri.host.toLowerCase();
  final Map<String, String> query;
  try {
    query = uri.queryParameters;
  } catch (_) {
    return null;
  }
  final target = switch (uri.path) {
    '/url' when _google.hasMatch(host) => query['q'] ?? query['url'],
    '/l.php' when RegExp(r'^lm?\.facebook\.com$').hasMatch(host) => query['u'],
    '/' when host == 'l.instagram.com' => query['u'],
    _ => null,
  };
  return target != null && isWebUrl(target) ? target : null;
}

final _google = RegExp(r'^(www\.)?google\.[a-z.]{2,6}$');
final _amazon = RegExp(r'(^|\.)amazon\.[a-z.]{2,6}$');

/// Parameters that are tracking on every site (whole names, lower case).
final _everywhere = RegExp(
  r'^(utm_.*|(mtm|matomo|pk|piwik|hsa)_.*|'
  // Click ids of ad networks and social media.
  r'gclid|gclsrc|dclid|wbraid|gbraid|gad_source|gad_campaignid|srsltid|_gl|_ga|fbclid|msclkid|twclid|ttclid|yclid|'
  r'ysclid|li_fat_id|igshid|igsh|epik|rb_clickid|wickedid|_openstat|'
  // Newsletters and marketing tools.
  r'mc_cid|mc_eid|mkt_tok|_hsenc|_hsmi|__hstc|__hssc|__hsfp|hsctatracking|vero_id|vero_conv|oly_enc_id|oly_anon_id|'
  r'ml_subscriber|ml_subscriber_hash|guccounter|guce_referrer|guce_referrer_sig)$',
);

/// Names that are tracking on these sites only.
final _sites = [
  (host: RegExp(r'(^|\.)(youtube\.com|youtu\.be)$'), parameters: RegExp(r'^(si|pp|feature|embeds_.*|source_ve_path)$')),
  (host: RegExp(r'(^|\.)spotify\.com$'), parameters: RegExp(r'^(si|nd|context|sp_cid)$')),
  (host: RegExp(r'(^|\.)(twitter|x)\.com$'), parameters: RegExp(r'^(s|t|ref_src|ref_url)$')),
  (
    host: RegExp(r'(^|\.)facebook\.com$'),
    parameters: RegExp(r'^(__cft__.*|__tn__|__xts__.*|mibextid|rdid|share_url|eav|paipv|hc_ref|fref)$'),
  ),
  (
    host: RegExp(r'(^|\.)tiktok\.com$'),
    parameters: RegExp(r'^(_r|_t|is_from_webapp|sender_device|sender_web_id|web_id|share_.*|u_code|tt_from)$'),
  ),
  (host: RegExp(r'(^|\.)reddit\.com$'), parameters: RegExp(r'^(share_id|rdt|ref|ref_source|correlation_id)$')),
  (host: RegExp(r'(^|\.)linkedin\.com$'), parameters: RegExp(r'^(trackingid|refid|lipi|trk|trkinfo|rcm)$')),
  (
    host: _amazon,
    parameters: RegExp(
      r'^(ref|ref_|tag|qid|sr|crid|sprefix|dib|dib_tag|content-id|p[df]_rd_.*|linkcode|linkid|camp|creative|'
      r'creativeasin|ascsubtag|_encoding|smid)$',
    ),
  ),
  (
    host: RegExp(r'(^|\.)ebay\.[a-z.]{2,6}$'),
    parameters: RegExp(r'^(_trkparms|_trksid|mkcid|mkevt|mkrid|campid|toolid|customid|amdata|ssspo|sssrc|ssuid)$'),
  ),
  (
    host: RegExp(r'(^|\.)aliexpress\.[a-z.]{2,6}$'),
    parameters: RegExp(r'^(spm|scm|scm_id|scm-url|pvid|algo_.*|aff_.*|gps-id|sk|terminal_id)$'),
  ),
  (
    host: _google,
    parameters: RegExp(
      r'^(ved|ei|sca_esv|sca_upv|sxsrf|gs_lp|gs_lcp|gs_lcrp|sclient|source|sourceid|oq|uact|aqs|biw|bih|dpr|rlz|iflsig|fbs|usg)$',
    ),
  ),
];
