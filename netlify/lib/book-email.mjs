// Copy for the book delivery email. Edit the words here; sending logic lives elsewhere.
export const FROM = 'Epsilon Chess <chess@mail.epsilonchess.org>';
export const SUBJECT = 'Your free copy of Chess Made Simple';

const INTRO = 'Thanks for confirming your subscription. Your free copy of Chess Made Simple is ready.';
const HOW = 'Every link opens your private book page. Choose the matching button there.';
const PRIVATE = 'Keep this email. The links are private to readers, so please don’t post them publicly.';
const WHY = 'You received this email because you asked for the book at epsilonchess.org and confirmed your subscription.';

const FORMATS = [
  ['Read in your browser', 'Read in browser'],
  ['PDF', 'Download PDF'],
  ['EPUB for e-readers', 'Download EPUB'],
  ['HTML for offline reading', 'Download HTML'],
  ['Listen online', 'Load audiobook'],
  ['Full audiobook (MP3)', 'Load audiobook, then Download MP3'],
  ['Individual chapters (ZIP)', 'Get chapters'],
];

const escape = (text) => text.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

// The page unlocks every edition with one key and has no per-format URLs,
// so all formats share the same link.
export function bookEmail(url) {
  const href = escape(url);
  const items = FORMATS.map(([name, button]) =>
    `<li style="margin:0 0 12px"><a href="${href}" style="color:#1a5fb4;font-weight:bold">${escape(name)}</a><br><span style="color:#555">Button: ${escape(button)}</span></li>`);
  return {
    from: FROM,
    reply_to: 'nate@epsilonchess.org',
    subject: SUBJECT,
    html: `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>${escape(SUBJECT)}</title></head>
<body style="margin:0;padding:24px;background:#fff;color:#111;font:16px/1.5 -apple-system,'Segoe UI',Arial,sans-serif">
<div style="max-width:560px;margin:0 auto">
<h1 style="font-size:24px">Chess Made Simple</h1>
<p>${escape(INTRO)}</p>
<p>${escape(HOW)}</p>
<ul style="padding-left:20px">
${items.join('\n')}
</ul>
<p>${escape(PRIVATE)}</p>
<p style="color:#555;font-size:13px">${escape(WHY)}</p>
</div></body></html>`,
    text: [INTRO, HOW, ...FORMATS.map(([name, button]) => `${name} (button: ${button})\n${url}`), PRIVATE, WHY].join('\n\n') + '\n',
  };
}

export function confirmationEmail(link) {
  const subject = 'Confirm your subscription to get Chess Made Simple';
  const intro = 'Confirm that you want the monthly Epsilon Records newsletter and your free copy of Chess Made Simple.';
  const instructions = 'Open the link and press Confirm subscription. The link expires in 12 hours. If you did not request this, ignore this email.';
  return {
    from: FROM, reply_to: 'nate@epsilonchess.org', subject,
    text: [intro, instructions, link, 'Epsilon Chess'].join('\n\n'),
    html: `<html lang="en"><body style="font:16px/1.6 sans-serif;color:#17231c">
<main style="max-width:520px;margin:auto;padding:24px"><strong>EPSILON CHESS</strong>
<h1>Chess Made Simple</h1><p>${intro}</p>
<p><a href="${escape(link)}" style="display:inline-block;background:#174d3a;color:white;padding:12px 18px">Review subscription</a></p>
<p>${instructions}</p></main></body></html>`,
  };
}
