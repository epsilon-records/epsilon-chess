// Runs in <head>, before the skip link exists, so #main cannot replace an emailed token.
window.emailFragment = location.hash.slice(1);
