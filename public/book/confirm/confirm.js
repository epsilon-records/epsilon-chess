const proof = window.emailFragment ?? location.hash.slice(1);
history.replaceState(null, '', location.pathname);
if (/^[\w-]{32}\.[\w-]{43}$/.test(proof)) {
  document.querySelector('input[name=token]').value = proof;
  document.querySelector('button').disabled = false;
  document.querySelector('#notice').hidden = true;
}
