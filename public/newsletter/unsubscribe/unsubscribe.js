const proof = window.emailFragment ?? location.hash.slice(1);
history.replaceState(null, '', location.pathname);
if (/^[\da-f]{32}\.[A-Za-z0-9_-]{43}$/.test(proof)) {
  document.querySelector('input[name=token]').value = proof;
  document.querySelector('button').disabled = false;
  document.querySelector('#notice').hidden = true;
}
