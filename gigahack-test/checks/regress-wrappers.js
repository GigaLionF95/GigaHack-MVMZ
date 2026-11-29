/* =============================================================================
   GigaHack test harness — checks/regress-wrappers.js
   Every alias hands back what the original returned, and passes every
   argument on.

   The engine's own versions of most hooked methods return nothing, so a
   wrapper that dropped the return value passed every check here — and crashed
   Cursed Armor 2 (MV 1.6.1). Its Z_Wolfzq_Base.js stores what playSe returns,
   the WebAudio buffer, to bend the pitch later; through GigaHack's recorder it
   got undefined and the game stopped on "reading '_sourceNode'". A plugin can
   also add parameters to any method, and a wrapper that forwards (obj, pos)
   cuts them off.

   No runtime check can catch this for methods whose stub returns nothing, so
   this one reads the source. Every call of a wrapper's `original` (or an
   addon slot's `made`) must:

     · not be a bare statement whose result is thrown away;
     · forward `arguments` — or a copy of them with leading values swapped —
       never an explicit, shorter list;
     · when its result is kept in a variable, have every later return in the
       wrapper return that variable, and not fall off the end.

   A wrapper that deliberately returns something else is listed in ALLOWED
   with the reason, so an exception is a decision written down here rather
   than a pattern the check stops looking at.
   ========================================================================== */
'use strict';

const fs = require('fs');
const path = require('path');
const acorn = require('acorn');

const PLUGINS = path.resolve(__dirname, '..', '..', 'gigahack', 'js', 'plugins');

/* file:wrapper-start-line is too brittle; key on the hook name instead. */
const ALLOWED = {
  // Answers a yes/no question; a truthy original result is returned as true.
  'Window_Message.isTriggered.auto': 'coerces the original answer to a boolean on purpose'
};

function walk(node, parents, cb) {
  if (!node || typeof node.type !== 'string') return;
  cb(node, parents);
  parents.push(node);
  for (const k of Object.keys(node)) {
    if (k === 'loc') continue;
    const v = node[k];
    if (Array.isArray(v)) v.forEach(c => walk(c, parents, cb));
    else if (v && typeof v.type === 'string') walk(v, parents, cb);
  }
  parents.pop();
}

function audit() {
  const problems = [];
  let calls = 0;
  for (const f of fs.readdirSync(PLUGINS).filter(n => /^GigaHack_.*\.js$/.test(n)).sort()) {
    const src = fs.readFileSync(path.join(PLUGINS, f), 'utf8');
    const ast = acorn.parse(src, { ecmaVersion: 2020, locations: true });
    walk(ast, [], (node, parents) => {
      if (node.type !== 'CallExpression') return;
      const c = node.callee;
      if (c.type !== 'MemberExpression' || c.computed || c.object.type !== 'Identifier') return;
      if (!/^(original|made)$/.test(c.object.name) || !/^(call|apply)$/.test(c.property.name)) return;
      calls++;
      const where = f + ':' + node.loc.start.line;
      let fn = null, hook = '';
      for (let i = parents.length - 1; i >= 0; i--) {
        if (!fn && /Function/.test(parents[i].type)) fn = parents[i];
        const p = parents[i];
        if (!hook && p.type === 'CallExpression' && p.callee.type === 'MemberExpression' &&
            p.callee.property && p.callee.property.name === 'install' &&
            p.arguments[0] && p.arguments[0].type === 'Literal') hook = p.arguments[0].value;
      }
      const label = where + (hook ? ' (' + hook + ')' : '');
      if (ALLOWED[hook]) return;

      // 1. arguments forwarded
      if (c.property.name === 'call') {
        problems.push(label + ': original.call(...) with an explicit argument list — forward arguments with apply');
      } else {
        const a = node.arguments[1];
        const txt = a ? src.slice(a.start, a.end) : '';
        if (!/\barguments\b|^args$/.test(txt)) {
          problems.push(label + ': original.apply(this, ' + txt + ') does not forward the call\'s arguments');
        }
      }

      // 2. result used
      const parent = parents[parents.length - 1];
      if (parent.type === 'ExpressionStatement') {
        problems.push(label + ': the original\'s return value is thrown away');
        return;
      }
      if (parent.type !== 'VariableDeclarator' || !fn) return;

      // 3. a kept result is returned on every later path
      const name = parent.id.name, after = parent.end;
      (function scan(n) {
        if (!n || typeof n.type !== 'string') return;
        if (n !== fn.body && /Function/.test(n.type)) return;
        if (n.type === 'ReturnStatement' && n.start > after) {
          const t = n.argument ? src.slice(n.argument.start, n.argument.end) : '';
          if (t.indexOf(name) < 0) {
            problems.push(label + ': line ' + n.loc.start.line + ' returns ' + (t || 'nothing') + ' instead of ' + name);
          }
        }
        for (const k of Object.keys(n)) {
          const v = n[k];
          if (Array.isArray(v)) v.forEach(scan); else if (v && typeof v.type === 'string') scan(v);
        }
      })(fn.body);
      const body = fn.body.body || [];
      const last = body[body.length - 1];
      if (last && last.type !== 'ReturnStatement' && last.type !== 'ThrowStatement') {
        problems.push(label + ': can end without returning ' + name);
      }
    });
  }
  return { calls, problems };
}

module.exports = async function (ctx) {
  const check = ctx.check;
  const r = audit();
  check('every wrapper of an engine method was found in the source (' + r.calls + ' calls of the original)',
    r.calls >= 100, String(r.calls));
  check('every wrapper returns what the original returned and forwards every argument',
    r.problems.length === 0, r.problems.slice(0, 12).join(' | '));

  /* The case that shipped, at runtime: the installed playSe wrapper must
     return its original's result. The harness's playSe returns nothing, so a
     stand-in original that returns a buffer is run through the very wrapper
     function GigaHack installed — its own source, rebound to a new original —
     which is what a game that loaded before GigaHack and returns a buffer
     looks like from inside. */
  const se = await ctx.ev(() => {
    const H = window.GigaHack.hooks || {};
    const out = {};
    ['AudioManager.playSe', 'AudioManager.playBgm', 'AudioManager.playBgs', 'AudioManager.playMe'].forEach(k => {
      const h = H[k];
      if (!h || !h.installed) { out[k] = 'not installed'; return; }
      const buffer = { _sourceNode: {}, tag: 'buffer' };
      let gotArgs = null;
      const stand = function () { gotArgs = Array.prototype.slice.call(arguments); return buffer; };
      // Rebuild the installed wrapper around the stand-in: same source text,
      // `original` bound to `stand`. Free variables it uses (record, logSe)
      // are reached through a tiny scope that forwards to harmless no-ops.
      let wrapper;
      try {
        // eslint-disable-next-line no-new-func
        wrapper = new Function('original', 'record', 'logSe', 'return (' + h.patched.toString() + ');')(stand, function () {}, true);
      } catch (e) { out[k] = 'rebuild failed: ' + e.message; return; }
      const got = wrapper.call(window.AudioManager, { name: '', volume: 0, pitch: 100, pan: 0 }, 7, 'extra');
      out[k] = { returned: got === buffer, args: gotArgs ? gotArgs.length : 0 };
    });
    return out;
  });
  const keys = Object.keys(se || {});
  const ok = keys.length === 4 && keys.every(k => se[k] && se[k].returned === true && se[k].args === 3);
  check('the audio recorders return the buffer a game\'s own playSe/playBgm/playBgs/playMe returns, and pass every argument on',
    ok, JSON.stringify(se));
};
