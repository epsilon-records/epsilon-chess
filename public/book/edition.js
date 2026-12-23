// Chess Made Simple: optional extras. The book is complete and readable without this file.
(() => {
  if (window.__chessMadeSimple) return;
  window.__chessMadeSimple = true;
  const root = document.documentElement;
  root.classList.add('has-js');
  const calm = matchMedia('(prefers-reduced-motion: reduce)');
  const dark = matchMedia('(prefers-color-scheme: dark)');
  const store = {
    get(key) {
      try {
        return localStorage.getItem(key);
      } catch {
        return null;
      }
    },
    set(key, value) {
      try {
        localStorage.setItem(key, value);
      } catch {
        // Storage may be blocked. The choice then lasts for this visit.
      }
    },
  };
  const saved = store.get('book-theme');
  if (saved === 'light' || saved === 'dark') root.dataset.theme = saved;

  const names = { p: 'pawn', n: 'knight', b: 'bishop', r: 'rook', q: 'queen', k: 'king' };
  const files = 'abcdefgh';

  // Turns the board part of a FEN into { e4: 'P', ... }.
  function parse(fen) {
    const map = {};
    fen.split('/').forEach((row, r) => {
      let f = 0;
      for (const c of row) {
        if (c >= '1' && c <= '8') f += Number(c);
        else map[files[f++] + (8 - r)] = c;
      }
    });
    return map;
  }
  const spot = (square) => [24 + 40 * files.indexOf(square[0]), 4 + 40 * (8 - Number(square[1]))];
  const describe = (map) =>
    Object.entries(map)
      .map(([sq, p]) => `${p < 'a' ? 'White' : 'Black'} ${names[p.toLowerCase()]} on ${sq}`)
      .join(', ');
  const svg = (name, attributes) => {
    const node = document.createElementNS('http://www.w3.org/2000/svg', name);
    for (const [key, value] of Object.entries(attributes)) node.setAttribute(key, value);
    return node;
  };
  function button(label, text, className) {
    const node = document.createElement('button');
    node.type = 'button';
    node.className = className;
    if (label) node.setAttribute('aria-label', label);
    node.textContent = text;
    return node;
  }

  function place(node, square) {
    const [x, y] = spot(square);
    node.dataset.s = square;
    node.setAttribute('transform', `translate(${x} ${y})`);
    node.style.transform = `translate(${x}px, ${y}px)`;
  }

  // Moves only the pieces that changed, so each step reads as a move.
  function show(board, target) {
    const layer = board.querySelector('.pieces');
    const spare = [];
    const missing = { ...target };
    for (const node of layer.querySelectorAll('.pc-on:not(.gone)')) {
      if (missing[node.dataset.s] === node.dataset.p) delete missing[node.dataset.s];
      else spare.push(node);
    }
    const touched = spare.map((node) => node.dataset.s);
    for (const [square, piece] of Object.entries(missing)) {
      touched.push(square);
      const index = spare.findIndex((node) => node.dataset.p === piece);
      if (index >= 0) {
        const [node] = spare.splice(index, 1);
        layer.append(node);
        place(node, square);
      } else {
        const node = svg('use', {
          href: `#p-${piece.toUpperCase()}`,
          x: 1,
          y: 1,
          width: 38,
          height: 38,
        });
        node.setAttribute('class', `pc-on ${piece < 'a' ? 'w' : 'b'}`);
        node.dataset.p = piece;
        place(node, square);
        layer.append(node);
      }
    }
    for (const node of spare) {
      node.classList.add('gone');
      if (calm.matches) node.remove();
      else setTimeout(() => node.remove(), 260);
    }
    return touched;
  }

  function mark(board, squares, className) {
    for (const square of squares) {
      const [x, y] = spot(square);
      board
        .querySelector('.marks')
        .append(svg('rect', { class: className, x, y, width: 40, height: 40 }));
    }
  }

  function setUpPlayer(player) {
    const lines = JSON.parse(player.dataset.lines);
    const holder = player.parentElement;
    const board = holder.querySelector('.bd');
    const caption = holder.querySelector('.cap');
    const dot = holder.querySelector('.dot');
    const original = { cap: caption?.textContent, alt: board.getAttribute('aria-label') };
    let line = lines[0];
    let ply = line.i;

    const tabs = document.createElement('div');
    tabs.className = 'tabs';
    tabs.setAttribute('role', 'group');
    tabs.setAttribute('aria-label', 'Choose a line');
    const controls = document.createElement('div');
    controls.className = 'controls';
    const first = button('Back to the start', '', 'step-btn first');
    const back = button('Previous move', '', 'step-btn back');
    const next = button('Next move', '', 'step-btn next-move');
    const status = document.createElement('p');
    status.className = 'status';
    status.setAttribute('role', 'status');
    controls.append(first, back, status, next);
    if (lines.length > 1) player.append(tabs);
    player.append(controls);

    const whiteMoved = (index) => (index % 2 === 0) === Boolean(line.w);
    const numbered = (index) => {
      const number = Math.floor((index + (line.w ? 0 : 1)) / 2) + 1;
      return `${number}${whiteMoved(index) ? '.' : '...'} ${line.m[index]}`;
    };
    function update(moved) {
      const map = parse(line.s[ply]);
      show(board, map);
      board.querySelector('.marks').replaceChildren();
      const last = ply > 0 ? line.m[ply - 1] : '';
      const whiteNext = ply > 0 ? !whiteMoved(ply - 1) : Boolean(line.w);
      if (last) {
        const before = parse(line.s[ply - 1]);
        const changed = Object.keys({ ...before, ...map }).filter((sq) => before[sq] !== map[sq]);
        mark(board, changed, 'was');
      }
      const mate = last.endsWith('#');
      for (const node of board.querySelectorAll('.pc-on.toppled')) {
        if (node.dataset.t) {
          node.setAttribute('transform', node.dataset.t);
          delete node.dataset.t;
        }
        node.classList.remove('toppled');
      }
      if (mate || last.endsWith('+')) {
        const king = whiteNext ? 'K' : 'k';
        const square = Object.keys(map).find((sq) => map[sq] === king);
        mark(board, [square], 'check');
        const node = mate && board.querySelector(`.pc-on[data-s="${square}"]:not(.gone)`);
        if (node) {
          node.dataset.t = node.getAttribute('transform');
          node.setAttribute('transform', node.dataset.t + ' rotate(78 20 20)');
          node.classList.add('toppled');
        }
      }
      const atDiagram = line === lines[0] && ply === line.i;
      const turn = mate ? 'Checkmate' : `${whiteNext ? 'White' : 'Black'} to move`;
      if (caption) {
        caption.textContent = atDiagram ? original.cap : turn;
        const whiteDot = atDiagram ? original.cap.startsWith('White') : whiteNext !== mate;
        dot.className = `dot ${whiteDot ? 'w' : 'b'}`;
      }
      board.setAttribute('aria-label', atDiagram && caption ? original.alt : describe(map));
      const suffix = mate ? ' Checkmate.' : last.endsWith('+') ? ' Check.' : '';
      status.textContent = last
        ? `${numbered(ply - 1)}${suffix}`
        : moved
          ? 'Start of the line'
          : 'Step through the moves';
      first.setAttribute('aria-disabled', String(ply === 0));
      back.setAttribute('aria-disabled', String(ply === 0));
      next.setAttribute('aria-disabled', String(ply === line.m.length));
    }
    function go(to) {
      if (to < 0 || to > line.m.length || to === ply) return;
      ply = to;
      update(true);
    }
    first.addEventListener('click', () => go(0));
    back.addEventListener('click', () => go(ply - 1));
    next.addEventListener('click', () => go(ply + 1));
    for (const item of lines) {
      const tab = button('', item.n, 'tab');
      tab.setAttribute('aria-pressed', String(item === line));
      tab.addEventListener('click', () => {
        line = item;
        ply = item.i;
        for (const other of tabs.children)
          other.setAttribute('aria-pressed', String(other === tab));
        update(true);
      });
      tabs.append(tab);
    }
    update(false);
  }

  function setUpTheme() {
    const toggle = document.getElementById('theme');
    const isDark = () => (root.dataset.theme ? root.dataset.theme === 'dark' : dark.matches);
    const sync = () => toggle.setAttribute('aria-pressed', String(isDark()));
    toggle.addEventListener('click', () => {
      root.dataset.theme = isDark() ? 'light' : 'dark';
      store.set('book-theme', root.dataset.theme);
      sync();
    });
    dark.addEventListener('change', sync);
    sync();
  }

  // The pawn in the header walks its eight squares as you read, then promotes.
  function setUpProgress() {
    const runner = document.querySelector('.runner');
    const lane = document.querySelector('.lane');
    const goal = document.querySelector('.finale');
    let queued = false;
    const draw = () => {
      queued = false;
      const end = goal.getBoundingClientRect().bottom + scrollY - innerHeight;
      const part = Math.min(1, Math.max(0, scrollY / Math.max(1, end)));
      runner.style.transform = `translateX(${part * (lane.clientWidth - lane.clientWidth / 8)}px)`;
      runner.classList.toggle('promoted', part > 0.995);
      [...lane.children].forEach((square, i) => square.classList.toggle('done', part * 7 >= i));
    };
    const ask = () => {
      if (!queued) requestAnimationFrame(draw);
      queued = true;
    };
    addEventListener('scroll', ask, { passive: true });
    addEventListener('resize', ask);
    draw();
  }

  function setUpAnswers() {
    const cover = document.getElementById('cover');
    const answers = [...document.querySelectorAll('.answer')];
    const covered = (answer, on) => {
      answer.classList.toggle('covered', on);
      answer.querySelector('.peek')?.remove();
      if (!on) return;
      const peek = button('', 'Lift the cover', 'btn peek');
      peek.addEventListener('click', () => {
        covered(answer, false);
        answer.tabIndex = -1;
        answer.focus({ preventScroll: true });
      });
      answer.append(peek);
    };
    const all = (on) => {
      cover.setAttribute('aria-checked', String(on));
      for (const answer of answers) covered(answer, on);
    };
    cover.addEventListener('click', () => {
      const on = cover.getAttribute('aria-checked') !== 'true';
      store.set('book-cover', on ? '1' : '');
      all(on);
    });
    if (store.get('book-cover')) all(true);
    addEventListener('beforeprint', () => {
      for (const answer of answers) answer.classList.remove('covered');
    });
  }

  // Point at a square in the text and it lights up on the diagram beside it.
  function setUpSquares() {
    const glow = (event, on) => {
      const word = event.target.closest?.('.sq');
      if (!word) return;
      const boards = [...word.closest('section').querySelectorAll('.bd')].filter((board) => {
        const box = board.getBoundingClientRect();
        return box.height && box.bottom > 40 && box.top < innerHeight - 40;
      });
      for (const board of boards) {
        for (const node of board.querySelectorAll('.point')) node.remove();
        if (on) mark(board, [word.textContent], 'point');
      }
    };
    addEventListener('pointerover', (event) => glow(event, true));
    addEventListener('pointerout', (event) => glow(event, false));
  }

  // The hero pieces look at the pointer and hop when poked.
  function setUpHero() {
    const hero = document.querySelector('.hero-art');
    const eyes = [...hero.querySelectorAll('.eye')];
    let last = 0;
    addEventListener('pointermove', (event) => {
      if (calm.matches || event.pointerType === 'touch' || event.timeStamp - last < 40) return;
      last = event.timeStamp;
      if (scrollY > innerHeight) return;
      for (const eye of eyes) {
        const box = eye.getBoundingClientRect();
        const dx = event.clientX - box.x - box.width / 2;
        const dy = event.clientY - box.y - box.height / 2;
        const far = Math.hypot(dx, dy) || 1;
        const reach = Math.min(2.2, far / 40);
        eye.lastChild.style.transform = `translate(${(dx / far) * reach}px, ${(dy / far) * reach}px)`;
      }
    });
    for (const piece of hero.querySelectorAll('.hero-pc')) {
      piece.addEventListener('pointerdown', () => {
        piece.classList.remove('boing');
        void piece.getBoundingClientRect();
        piece.classList.add('boing');
      });
    }
  }

  function setUpFinale() {
    const take = document.getElementById('take');
    const finale = document.querySelector('.finale');
    take.addEventListener('click', () => {
      const won = finale.classList.toggle('won');
      take.textContent = won ? 'Set the pieces up again' : 'Take the rook';
      document.getElementById('cheer').textContent = won
        ? 'You checked first. The rook is yours, and your pawn is a queen.'
        : '';
    });
  }

  document.addEventListener('DOMContentLoaded', () => {
    setUpTheme();
    for (const player of document.querySelectorAll('.player')) setUpPlayer(player);
    setUpProgress();
    setUpAnswers();
    setUpSquares();
    setUpHero();
    setUpFinale();
  });
})();
