// Keep live catalog links consistent with outbound_rel in scripts/build_website.py.
function souloOutboundRel(url) {
  const host = new URL(url, location.href).hostname.replace(/\.+$/, '');
  return /(^|\.)(dkluge|niupanpan)\.com$/.test(host)
    ? 'noopener noreferrer'
    : 'noopener noreferrer nofollow';
}
