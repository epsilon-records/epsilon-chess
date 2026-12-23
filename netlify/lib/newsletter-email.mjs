// The Epsilon Chess newsletter emails. The words live in netlify/i18n/; sending logic lives elsewhere.
import { t } from './i18n.mjs';

export const FROM = 'Epsilon Chess <newsletter@mail.epsilonchess.org>';
export const DEFAULT_REPLY_TO = 'nate@epsilonchess.org';

const escape = (text) => String(text).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

function layout({ locale, subject, kicker, heading, paragraphs, link, button, note }) {
  const href = escape(link);
  return {
    subject,
    html: `<!doctype html>
<html lang="${locale}"><body style="margin:0;padding:24px;background:#fff;color:#111;font:16px/1.5 -apple-system,'Segoe UI',Arial,sans-serif">
<div style="max-width:560px;margin:0 auto">
<p style="font-weight:bold;letter-spacing:.04em">EPSILON CHESS</p>
<h1 style="font-size:24px">${escape(heading)}</h1>
<p style="color:#555">${escape(kicker)}</p>
${paragraphs.map((text) => `<p>${escape(text)}</p>`).join('\n')}
<p><a href="${href}" style="display:inline-block;background:#174d3a;color:#fff;padding:12px 18px;text-decoration:none">${escape(button)}</a></p>
<p style="color:#555;font-size:13px">${escape(note)}</p>
</div></body></html>`,
    text:
      [kicker, heading, ...paragraphs, `${button}: ${link}`, note, 'Epsilon Chess'].join('\n\n') +
      '\n',
  };
}

export function confirmationEmail(link, stopLink, replyTo, locale = 'en') {
  const say = (key, params) => t(locale, 'email', key, params);
  return {
    from: FROM,
    reply_to: replyTo,
    ...layout({
      locale,
      subject: say('newsConfirmSubject'),
      kicker: say('newsConfirmKicker'),
      heading: say('newsConfirmHeading'),
      paragraphs: [say('newsConfirmIntro'), say('confirmHow')],
      link,
      button: say('newsConfirmHeading'),
      note: say('newsConfirmCopy', { link }) + '\n\n' + say('newsConfirmStop', { link: stopLink }),
    }),
  };
}

export function welcomeEmail(stopLink, replyTo, locale = 'en') {
  const say = (key) => t(locale, 'email', key);
  return {
    from: FROM,
    reply_to: replyTo,
    ...layout({
      locale,
      subject: say('welcomeSubject'),
      kicker: 'Epsilon Chess',
      heading: say('welcomeHeading'),
      paragraphs: [say('welcomeIntro'), say('welcomeExpect')],
      link: stopLink,
      button: say('welcomeButton'),
      note: say('welcomeWhy'),
    }),
  };
}
