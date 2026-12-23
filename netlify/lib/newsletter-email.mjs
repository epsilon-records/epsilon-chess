// Copy for the Epsilon Chess newsletter emails. Edit the words here; sending logic lives elsewhere.
export const FROM = 'Epsilon Chess <newsletter@mail.epsilonchess.org>';
export const DEFAULT_REPLY_TO = 'nate@epsilonchess.org';

const escape = (text) => String(text).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

function layout({ subject, kicker, heading, paragraphs, link, button, note }) {
  const href = escape(link);
  return {
    subject,
    html: `<!doctype html>
<html lang="en"><body style="margin:0;padding:24px;background:#fff;color:#111;font:16px/1.5 -apple-system,'Segoe UI',Arial,sans-serif">
<div style="max-width:560px;margin:0 auto">
<p style="font-weight:bold;letter-spacing:.04em">EPSILON CHESS</p>
<h1 style="font-size:24px">${escape(heading)}</h1>
<p style="color:#555">${escape(kicker)}</p>
${paragraphs.map((text) => `<p>${escape(text)}</p>`).join('\n')}
<p><a href="${href}" style="display:inline-block;background:#174d3a;color:#fff;padding:12px 18px;text-decoration:none">${escape(button)}</a></p>
<p style="color:#555;font-size:13px">${escape(note)}</p>
</div></body></html>`,
    text: [kicker, heading, ...paragraphs, `${button}: ${link}`, note, 'Epsilon Chess'].join('\n\n') + '\n',
  };
}

export function confirmationEmail(link, stopLink, replyTo) {
  const subject = 'Confirm your Epsilon Chess newsletter subscription';
  const intro = 'Confirm that you want to receive the monthly Epsilon Chess newsletter by email.';
  const instructions = 'Open the link and press Confirm subscription. The link expires in 12 hours. If you did not request this, ignore this email.';
  const stop = 'You can withdraw at any time: ' + stopLink;
  return {
    from: FROM,
    reply_to: replyTo,
    ...layout({ subject, kicker: 'Monthly newsletter', heading: 'Confirm subscription', paragraphs: [intro, instructions], link, button: 'Confirm subscription', note: 'If the button does not work, copy this link: ' + link + '\n\n' + stop }),
  };
}

export function welcomeEmail(stopLink, replyTo) {
  const subject = 'Welcome to the Epsilon Chess newsletter';
  const intro = 'Thanks for confirming. You are subscribed to the monthly Epsilon Chess newsletter from Epsilon Records.';
  const expect = 'Look out for the next issue by email. You can unsubscribe at any time.';
  return {
    from: FROM,
    reply_to: replyTo,
    ...layout({ subject, kicker: 'Epsilon Chess', heading: 'You are subscribed', paragraphs: [intro, expect], link: stopLink, button: 'Unsubscribe from this newsletter', note: 'This email was sent because you confirmed your subscription at epsilonchess.org.' }),
  };
}
