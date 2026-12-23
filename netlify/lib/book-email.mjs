// The book delivery emails. The words live in netlify/i18n/; sending logic lives elsewhere.
import { t } from './i18n.mjs';

export const FROM = 'Epsilon Chess <chess@mail.epsilonchess.org>';

const FORMATS = ['Read', 'Pdf', 'Epub', 'Html', 'Listen', 'Mp3', 'Chapters'];

const escape = (text) => text.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

// The page unlocks every edition with one key and has no per-format URLs,
// so all formats share the same link.
export function bookEmail(url, locale = 'en') {
  const say = (key, params) => t(locale, 'email', key, params);
  const subject = say('bookSubject');
  const href = escape(url);
  const formats = FORMATS.map((format) => [say('format' + format), say('button' + format)]);
  const items = formats.map(
    ([format, name]) =>
      `<li style="margin:0 0 12px"><a href="${href}" style="color:#1a5fb4;font-weight:bold">${escape(format)}</a><br><span style="color:#555">${escape(say('button', { name }))}</span></li>`,
  );
  return {
    from: FROM,
    reply_to: 'nate@epsilonchess.org',
    subject,
    html: `<!doctype html>
<html lang="${locale}"><head><meta charset="utf-8"><title>${escape(subject)}</title></head>
<body style="margin:0;padding:24px;background:#fff;color:#111;font:16px/1.5 -apple-system,'Segoe UI',Arial,sans-serif">
<div style="max-width:560px;margin:0 auto">
<h1 style="font-size:24px">Chess Made Simple</h1>
<p>${escape(say('bookIntro'))}</p>
<p>${escape(say('bookHow'))}</p>
<ul style="padding-left:20px">
${items.join('\n')}
</ul>
<p>${escape(say('bookPrivate'))}</p>
<p style="color:#555;font-size:13px">${escape(say('bookWhy'))}</p>
</div></body></html>`,
    text:
      [
        say('bookIntro'),
        say('bookHow'),
        ...formats.map(([format, name]) => `${format} ${say('buttonInline', { name })}\n${url}`),
        say('bookPrivate'),
        say('bookWhy'),
      ].join('\n\n') + '\n',
  };
}

export function confirmationEmail(link, locale = 'en') {
  const say = (key) => t(locale, 'email', key);
  const intro = say('bookConfirmIntro');
  const instructions = say('confirmHow');
  return {
    from: FROM,
    reply_to: 'nate@epsilonchess.org',
    subject: say('bookConfirmSubject'),
    text: [intro, instructions, link, 'Epsilon Chess'].join('\n\n'),
    html: `<html lang="${locale}"><body style="font:16px/1.6 sans-serif;color:#17231c">
<main style="max-width:520px;margin:auto;padding:24px"><strong>EPSILON CHESS</strong>
<h1>Chess Made Simple</h1><p>${escape(intro)}</p>
<p><a href="${escape(link)}" style="display:inline-block;background:#174d3a;color:white;padding:12px 18px">${escape(say('bookConfirmButton'))}</a></p>
<p>${escape(instructions)}</p></main></body></html>`,
  };
}
