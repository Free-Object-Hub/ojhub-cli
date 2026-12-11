// aw-v2.js - Action Write v2
// Тест-раннер для Object Hub. Писался под 0.99.2 (GHE 2.2 / newHelper 2.2).
// В core.min.js НЕ входит: грузится по требованию, в прод-бандл не попадает.
// Код ES8 без optional chaining: должен жить и на старых браузерах.
//
// ЗАГРУЗКА (консоль, на любой странице сайта):
//   document.head.appendChild(Object.assign(document.createElement('script'),{src:scritpsUrl+'/aw-v2.js'}))
//   aw2.open()                // плавающая панель (свой div, не X10, чтобы не мешать аудиту)
//   aw2.run('audit-page')     // один сценарий
//   aw2.runAll()              // все
//   copy(aw2.text())          // отчёт одним куском (вставляется в vim)
//
// ИДЕЯ
//   1. Элементы ищем по data-trans (ключ перевода, одинаков на всех языках), если его нет:
//      'css:селектор' (сырой _.$.q). Ничего в разметке инструментировать не надо.
//   2. Раннер сам по себе ловит классы багов без единого сценария (aw2.audit):
//        missing-key   data-trans-ключа нет в пакете (в окне торчит WINDOW-xxx)
//        stale-trans   текст элемента не равен переводу (lang.replace не дотянулся)
//        dead-handler  onclick зовёт функцию, которой нет
//        dup-id        одинаковые id (J.id() берёт первый, остальные мертвы)
//        ghost-text    undefined / NaN / [object Object] / {winId} / ${...} в видимом тексте
//        broken-img    картинка не загрузилась
//        js-error, unhandled-rejection, console-error/warn, req-fail, server-leak
//   3. Сценарии - данные: массив шагов, как в aw.js (0.97.8), только без aw-actname.
//
// ШАГИ СЦЕНАРИЯ (ключ шага = действие)
//   {click: spec, waitReq: 'newsPost'}   клик + ждать запрос, url которого содержит подстроку
//   {type: spec, value: 'текст'}         ввод (input + change)
//   {select: spec, value: 'RU'}
//   {see: spec}  {gone: spec}            есть и виден / исчез
//   {text: spec, has: 'x'} | {is: 'x'}   проверка textContent
//   {trans: 'ключ'}                      текст элемента равен _.lang.main[ключ]
//   {route: 'wiki'}                      replaceState + _.link.get() (без клика)
//   {lang: 'EN'}  {wait: мс}  {settle: true}  {audit: true | селектор | {jail:0}}
//   {call: async (aw2, ctx)=>{}}         произвольный код (false = провал)
//   {reqSeen: 'подстрока'}               за сценарий был такой запрос и он ok
//   {noErrors: true}                     за сценарий не появилось error-проблем
//   общие поля: timeout, fast (не ждать тишины после шага), soft (провал не обрывает),
//               force (пробить denyClick)
//   spec: 'ключ' | 'css:селектор' | {t:'ключ', css:'..', text:'..', nth:0|-1,
//                                    within:'селектор'|element|{jail:N}, any:true}
//   any:true = искать и среди скрытых (по умолчанию только видимые:
//   в шапке дубли для телефона и десктопа).

if (window.aw2 && window.aw2.unhook) window.aw2.unhook(); // повторная загрузка

window.aw2 = {
	cfg: {
		timeout: 3000,        // ожидание элемента, мс
		settleQuiet: 250,     // тишина в DOM, мс
		settleMax: 5000,      // потолок ожидания тишины
		// клики по onclick, похожим на разрушительные, режутся (force:true пробивает)
		denyClick: /delet|remov|drop|logout|exit|\bban|clear|destroy|reset|unsubscr/i,
		denyRoute: /admin|logout|exit|delet|remov|devpanel/i,
		blockWrites: false,   // true: любой не-GET запрос режется (read-only прогон на проде)
		langs: null,          // null = Object.keys(langNames)
		ignoreWarn: [/link\.get\(\) called/],
		isVisible: null       // можно подменить функцией
	},
	scenarios: {}, results: {}, problems: [], reqs: [], pending: 0,
	_pmap: {}, _hooked: false, _cur: '', _tag: '', _lastJsErr: '',

	// #region HOOKS
	hook() {
		if (aw2._hooked) return;
		aw2._hooked = true;
		if (window._ && _.http && _.http.req) {
			// единая точка: get/post зовут window[_].http.req динамически, обёртка видит всё
			aw2._origReq = _.http.req;
			_.http.req = function(method, url) {
				let rec = {method: method, url: String(url), status: 'pending', t0: performance.now()};
				aw2.reqs.push(rec);
				if (aw2.cfg.blockWrites && method !== 'GET') {
					rec.status = 'blocked';
					return Promise.reject(new Error('aw2: write blocked'));
				}
				aw2.pending++;
				let p = aw2._origReq.apply(this, arguments);
				let fin = (st, err)=>{
					rec.status = st;
					rec.ms = Math.round(performance.now() - rec.t0);
					if (err) rec.err = err.message;
					aw2.pending--;
				};
				p.then(r=>{
					fin('ok');
					aw2.scanBody(rec, r);
				}, e=>{
					fin('fail', e);
					aw2.report('req-fail', `${method} ${rec.url} -> ${e && e.message}`, 'error');
				});
				return p;
			};
		}
		aw2._con = {};
		['warn', 'error'].forEach(k=>{
			let o = console[k];
			aw2._con[k] = o;
			console[k] = function() {
				try { aw2.onConsole(k, Array.prototype.slice.call(arguments)); } catch (e) {}
				return o.apply(console, arguments);
			};
		});
		aw2._onerr = e=>{
			aw2._lastJsErr = String(e.message || 'error');
			aw2.report('js-error', `${aw2._lastJsErr} @${String(e.filename || '').split('/').pop()}:${e.lineno}`, 'error');
		};
		aw2._onrej = e=>aw2.report('unhandled-rejection', String(e.reason && e.reason.message || e.reason), 'error');
		window.addEventListener('error', aw2._onerr);
		window.addEventListener('unhandledrejection', aw2._onrej);
	},
	unhook() {
		if (!aw2._hooked) return;
		aw2._hooked = false;
		if (aw2._origReq) _.http.req = aw2._origReq;
		for (let k in aw2._con) console[k] = aw2._con[k];
		window.removeEventListener('error', aw2._onerr);
		window.removeEventListener('unhandledrejection', aw2._onrej);
	},
	onConsole(k, a) {
		let m = a.map(x=>x instanceof Error ? x.message : String(x)).join(' ');
		if (aw2.cfg.ignoreWarn.some(r=>r.test(m))) return;
		let t = /lang> (.+?) is undefined/.exec(m);
		if (t) return aw2.report('missing-key', t[1], 'error');
		// _.err.handleGlobal дублирует window.onerror в console.error
		if (k === 'error' && aw2._lastJsErr && m.indexOf(aw2._lastJsErr) === 0) return;
		aw2.report('console-' + k, m.slice(0, 160), k === 'error' ? 'error' : 'warn');
	},
	// те же признаки утечек, что LEAK_RE в !TESTS/register_login.sh
	scanBody(rec, r) {
		if (typeof r !== 'string') return;
		let s = r.length > 200000 ? r.slice(0, 200000) : r, m;
		if ((m = /SQL syntax|Error 1[0-9]{3}|goroutine|panic:|runtime error|nil pointer|\.go:[0-9]+/.exec(s)))
			aw2.report('server-leak', `${rec.url} :: ${m[0]}`, 'error');
		else if ((m = /\/home\/|\/usr\//.exec(s)))
			aw2.report('server-leak', `${rec.url} :: ${m[0]}`, 'warn');
	},
	report(kind, msg, sev, ctx) {
		let id = kind + '|' + msg, p = aw2._pmap[id];
		if (!p) {
			p = aw2._pmap[id] = {kind: kind, msg: msg, sev: sev || 'error', n: 0, at: aw2._cur, ctx: ctx || '', tags: []};
			aw2.problems.push(p);
		}
		p.n++;
		if (aw2._tag && p.tags.indexOf(aw2._tag) === -1) p.tags.push(aw2._tag);
		return p;
	},
	clear() {
		aw2.problems = []; aw2._pmap = {}; aw2.reqs = []; aw2.results = {};
		aw2.ui();
	},
	// #endregion

	// #region FIND
	esc: s=>String(s).replace(/["\\]/g, '\\$&'),
	sleep: ms=>new Promise(r=>setTimeout(r, ms)),
	qa(sel, root) {
		root = root || document;
		return Array.prototype.slice.call(window._ && _.$ && _.$.qa ? _.$.qa(sel, root) : root.querySelectorAll(sel));
	},
	inUi: el=>!!(el.closest && el.closest('#aw2-ui')),
	hasLang: ()=>!!(window._ && _.lang && _.lang.main && typeof _.lang.replace === 'function'),
	visible(el) {
		if (aw2.cfg.isVisible) return aw2.cfg.isVisible(el);
		if (!el.getClientRects().length) return false;
		let s = getComputedStyle(el);
		return s.visibility !== 'hidden' && s.display !== 'none';
	},
	path(el) {
		let out = [];
		for (let e = el; e && e.nodeType === 1 && out.length < 3; e = e.parentElement)
			out.push(e.tagName.toLowerCase() + (e.id ? '#' + e.id : '') +
				(typeof e.className === 'string' && e.className.trim() ? '.' + e.className.trim().split(/\s+/)[0] : ''));
		return out.join(' < ');
	},
	scope(w) {
		if (!w) return document;
		if (w.nodeType) return w;
		if (typeof w === 'object' && w.jail !== undefined) {
			let J = window.Jexec && Jexec(w.jail);
			return J ? J.helperMain : null;
		}
		return aw2.qa(String(w))[0] || null;
	},
	norm(spec) {
		if (typeof spec === 'string') return spec.indexOf('css:') === 0 ? {css: spec.slice(4)} : {t: spec};
		return spec || {};
	},
	show(spec) {
		return typeof spec === 'string' ? spec : JSON.stringify(spec, (k, v)=>v && v.nodeType ? '<element>' : v);
	},
	findAll(spec) {
		let s = aw2.norm(spec), root = aw2.scope(s.within);
		if (!root) return [];
		let sel = s.css || `[data-trans="${aw2.esc(s.t)}"]`;
		let list = aw2.qa(sel, root).filter(e=>!aw2.inUi(e));
		if (s.text) list = list.filter(e=>e.textContent.indexOf(s.text) !== -1);
		if (!s.any) list = list.filter(aw2.visible);
		return list;
	},
	find(spec) {
		let l = aw2.findAll(spec), n = aw2.norm(spec).nth || 0;
		return l[n < 0 ? l.length + n : n] || null;
	},
	// data-trans часто стоит на самой кнопке, но бывает и на листовом span внутри неё
	actor: el=>el.closest('button,a,input,select,label,summary,[onclick]') || el,
	field(el) {
		if (/^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName)) return el;
		return el.querySelector('input,textarea,select') ||
			(el.parentElement && el.parentElement.querySelector('input,textarea,select'));
	},
	denied(el) {
		let code = (aw2.actor(el).getAttribute('onclick') || '') + (el.getAttribute('onclick') || '');
		return aw2.cfg.denyClick.test(code) ? code.slice(0, 70) : '';
	},
	setValue(el, v) {
		let proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype :
			el.tagName === 'SELECT' ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
		let d = Object.getOwnPropertyDescriptor(proto, 'value');
		if (d && d.set) d.set.call(el, v); else el.value = v;
		el.dispatchEvent(new Event('input', {bubbles: true}));
		el.dispatchEvent(new Event('change', {bubbles: true}));
	},
	// #endregion

	// #region WAIT
	// MutationObserver + страховочный интервал (видимость меняется и без мутаций DOM)
	waitFor(fn, ms) {
		return new Promise(res=>{
			let done = false, mo, tm, iv;
			let end = v=>{
				if (done) return;
				done = true;
				mo.disconnect(); clearTimeout(tm); clearInterval(iv);
				res(v);
			};
			let tick = ()=>{
				let v;
				try { v = fn(); } catch (e) { v = null; }
				if (v) end(v);
			};
			mo = new MutationObserver(tick);
			mo.observe(document.documentElement, {childList: true, subtree: true, attributes: true});
			iv = setInterval(tick, 100);
			tm = setTimeout(()=>end(null), ms || aw2.cfg.timeout);
			tick();
		});
	},
	// тишина = нет запросов в полёте и DOM не менялся settleQuiet мс.
	// attributes не слушаем: анимации/FPS-счётчик мутировали бы style вечно
	settle(quiet, max) {
		quiet = quiet || aw2.cfg.settleQuiet;
		max = max || aw2.cfg.settleMax;
		return new Promise(res=>{
			let t0 = performance.now(), last = t0;
			let mo = new MutationObserver(()=>{ last = performance.now(); });
			mo.observe(document.documentElement, {childList: true, subtree: true, characterData: true});
			let iv = setInterval(()=>{
				let n = performance.now();
				if ((aw2.pending === 0 && n - last >= quiet) || n - t0 >= max) {
					clearInterval(iv); mo.disconnect();
					res(aw2.pending === 0);
				}
			}, 50);
		});
	},
	// #endregion

	// #region LANG / ROUTE
	// lang.replace ставит _.lang.main и переводит DOM, localStorage не трогает: свип безопасен
	async setLang(name) {
		await _.lang.replace(name);
		await aw2.settle();
	},
	// то же, что цикл в lang.replace, но для готового пакета (возврат языка после свипа)
	retranslate() {
		let L = _.lang, comp = (L.composer || 'data-trans-compose').trim();
		aw2.qa('[data-trans]').forEach(el=>{
			let key = el.getAttribute('data-trans'), text = L.main[key] || key, tag = el.tagName;
			if (tag === 'IMG') el.src = text;
			else if (tag === 'INPUT' || tag === 'TEXTAREA') el[el.type === 'submit' ? 'value' : 'placeholder'] = text;
			else {
				let c = el.getAttribute(comp);
				el.innerHTML = c ? L.compose(c, text) : text;
			}
		});
	},
	// обход таблицы роутера: функции без динамических сегментов (:id)
	routes(dir, base, out) {
		dir = dir || _.link.actions; base = base || ''; out = out || [];
		for (let k in dir) {
			if (k.charAt(0) === ':') continue;
			let v = dir[k];
			if (typeof v === 'function') out.push(base + k);
			else if (v && typeof v === 'object') aw2.routes(v, base + k, out);
		}
		return out;
	},
	go(route) {
		history.replaceState(null, null, '?' + route);
		try { _.link.get(); } catch (e) { aw2.report('route-throw', `${route}: ${e && e.message}`, 'error'); }
	},
	// #endregion

	// #region AUDIT
	transState(el) {
		let L = _.lang, key = el.getAttribute('data-trans'), main = L.main || {}, tag = el.tagName;
		if (!(key in main)) return 'missing';
		let exp = main[key];
		if (tag === 'IMG') return el.getAttribute('src') === exp ? '' : 'stale';
		if (tag === 'INPUT' || tag === 'TEXTAREA') {
			let isBtn = /^(submit|button|reset)$/.test(el.type);
			return (isBtn ? el.value : el.getAttribute('placeholder')) === exp ? '' : 'stale';
		}
		if (el.getAttribute((L.composer || 'data-trans-compose').trim())) return ''; // composer: текст не равен ключу by design
		if (el.innerHTML === exp) return '';
		let d = document.createElement('div');
		d.innerHTML = exp;
		return d.textContent.trim() === el.textContent.trim() ? '' : 'stale';
	},
	// typeof в глобальной области, включая let/const верхнего уровня (их нет в window).
	// Если CSP режет eval, падаем на window[name]
	_gt: {},
	gtype(n) {
		if (n in aw2._gt) return aw2._gt[n];
		let t;
		try { t = (0, eval)('typeof ' + n); } catch (e) { t = typeof window[n]; }
		return aw2._gt[n] = t;
	},
	audit(root) {
		let before = aw2.problems.length, r = aw2.scope(root) || document;
		if (aw2.hasLang())
			aw2.qa('[data-trans]', r).forEach(el=>{
				if (aw2.inUi(el)) return;
				let st = aw2.transState(el), key = el.getAttribute('data-trans');
				if (st === 'missing') aw2.report('missing-key', key, 'error', aw2.path(el));
				else if (st === 'stale') aw2.report('stale-trans', key, 'warn', aw2.path(el));
			});
		let SKIP = /^(if|for|while|switch|return|function|typeof|new|void|await|async|var|let|const)$/;
		aw2.qa('[onclick],[onchange],[oninput],[onsubmit]', r).forEach(el=>{
			if (aw2.inUi(el)) return;
			['onclick', 'onchange', 'oninput', 'onsubmit'].forEach(a=>{
				let code = el.getAttribute(a);
				if (!code) return;
				code.split(';').forEach(part=>{
					let m = /^\s*(?:return\s+)?([A-Za-z_$][\w$]*)\s*\(/.exec(part);
					if (m && !SKIP.test(m[1]) && aw2.gtype(m[1]) !== 'function')
						aw2.report('dead-handler', `${m[1]}() не определена`, 'error', aw2.path(el));
				});
			});
		});
		let ids = {};
		aw2.qa('[id]').forEach(el=>{
			if (!el.id || aw2.inUi(el)) return;
			ids[el.id] = (ids[el.id] || 0) + 1;
			if (ids[el.id] === 2) aw2.report('dup-id', el.id, 'warn', aw2.path(el));
		});
		aw2.qa('img', r).forEach(el=>{
			if (el.getAttribute('src') && el.complete && el.naturalWidth === 0 && aw2.visible(el))
				aw2.report('broken-img', el.getAttribute('src').slice(0, 100), 'warn', aw2.path(el));
		});
		let GHOST = /\bundefined\b|\[object Object\]|\bNaN\b|\{winId\}|\$\{[^}]*\}/, n = 0,
			tw = document.createTreeWalker(r === document ? document.body : r, NodeFilter.SHOW_TEXT, null, false), t;
		while ((t = tw.nextNode()) && n++ < 20000) {
			let pe = t.parentElement;
			if (!pe || /^(SCRIPT|STYLE|TEXTAREA|CODE|PRE|NOSCRIPT)$/.test(pe.tagName) || aw2.inUi(pe)) continue;
			let m = GHOST.exec(t.nodeValue);
			if (m) aw2.report('ghost-text', `${m[0]} :: ${t.nodeValue.trim().slice(0, 50)}`, 'warn', aw2.path(pe));
		}
		return aw2.problems.length - before;
	},
	// #endregion

	// #region RUNNER
	register(name, steps) { aw2.scenarios[name] = steps; },
	async step(s, ctx) {
		const ok = m=>({ok: true, msg: m}), bad = m=>({ok: false, msg: m});
		let tmo = s.timeout || aw2.cfg.timeout, from = aw2.reqs.length, el, spec, key;
		if ('wait' in s) { await aw2.sleep(s.wait); return ok(`пауза ${s.wait}мс`); }
		if ('settle' in s) return ok(await aw2.settle() ? 'тихо' : 'DOM не успокоился (не ошибка)');
		if ('call' in s) return await s.call(aw2, ctx) === false ? bad('call вернул false') : ok('call');
		if ('lang' in s) { await aw2.setLang(s.lang); return ok(`язык ${s.lang}`); }
		if ('audit' in s) return ok(`audit, новых проблем: ${aw2.audit(s.audit === true ? null : s.audit)}`);
		if ('reqSeen' in s) {
			let r = aw2.reqs.slice(ctx._from).filter(q=>q.url.indexOf(s.reqSeen) !== -1);
			if (!r.length) return bad(`не было запроса *${s.reqSeen}*`);
			return r.every(q=>q.status === 'ok') ? ok(`запрос *${s.reqSeen}* ok (${r.length})`) : bad(`запрос *${s.reqSeen}*: ${r.map(q=>q.status).join(',')}`);
		}
		if ('noErrors' in s) {
			let e = aw2.problems.slice(ctx._p0).filter(p=>p.sev === 'error');
			return e.length ? bad(`error-проблем: ${e.length} (${e[0].kind}: ${e[0].msg.slice(0, 60)})`) : ok('ошибок нет');
		}
		if ('route' in s) aw2.go(s.route);
		else {
			key = ['click', 'type', 'select', 'see', 'gone', 'text', 'trans'].filter(k=>k in s)[0];
			if (!key) return bad(`неизвестный шаг: ${Object.keys(s).join(',')}`);
			spec = s[key];
			if (key === 'gone')
				return await aw2.waitFor(()=>!aw2.find(spec), tmo) ? ok('исчез') : bad(`всё ещё есть: ${aw2.show(spec)}`);
			el = await aw2.waitFor(()=>aw2.find(spec), tmo);
			if (!el) return bad(`не найден: ${aw2.show(spec)}`);
			if (key === 'see') return ok(`виден: ${aw2.show(spec)}`);
			if (key === 'text') {
				let tx = el.textContent;
				if ('is' in s) return tx.trim() === s.is ? ok('текст совпал') : bad(`ожидалось "${s.is}", получено "${tx.trim().slice(0, 60)}"`);
				return tx.indexOf(s.has) !== -1 ? ok(`текст содержит "${s.has}"`) : bad(`нет "${s.has}" в "${tx.trim().slice(0, 60)}"`);
			}
			if (key === 'trans') {
				let tk = aw2.norm(spec).t, st = tk && aw2.transState(el);
				return st ? bad(`${tk}: ${st}`) : ok(`${tk}: перевод на месте`);
			}
			if (key === 'click') {
				let d = !s.force && aw2.denied(el);
				if (d) return bad(`denyClick: ${d} (force:true пробивает)`);
				aw2.actor(el).click();
			} else {
				let f = aw2.field(el);
				if (!f) return bad(`нет поля ввода в ${aw2.show(spec)}`);
				aw2.setValue(f, s.value);
			}
		}
		// слушаем с индекса ДО действия: запрос не проскочит мимо (гонка aw.js v1)
		if (s.waitReq) {
			let rec = await aw2.waitFor(()=>{
				for (let i = from; i < aw2.reqs.length; i++) {
					let q = aw2.reqs[i];
					if (q.url.indexOf(s.waitReq) !== -1 && q.status !== 'pending') return q;
				}
				return null;
			}, tmo);
			if (!rec) return bad(`нет ответа на *${s.waitReq}*`);
			if (rec.status !== 'ok') return bad(`*${s.waitReq}*: ${rec.status} ${rec.err || ''}`);
		}
		if (!s.fast) await aw2.settle();
		return ok(key ? `${key}: ${aw2.show(spec)}` : `route ${s.route}`);
	},
	async run(name) {
		let steps = aw2.scenarios[name];
		if (!steps) return null;
		aw2.hook();
		let res = aw2.results[name] = {status: 'run', log: []},
			ctx = {_from: aw2.reqs.length, _p0: aw2.problems.length};
		aw2.ui();
		for (let i = 0; i < steps.length; i++) {
			let r;
			aw2._cur = `${name}#${i + 1}`;
			try { r = await aw2.step(steps[i], ctx); }
			catch (e) { r = {ok: false, msg: 'исключение: ' + (e && e.message || e)}; }
			res.log.push({i: i + 1, step: steps[i], ok: r.ok, msg: r.msg});
			if (!r.ok && !steps[i].soft) { res.status = 'fail'; break; }
		}
		let np = aw2.problems.slice(ctx._p0);
		res.problems = np.length;
		if (res.status === 'run') res.status = np.some(p=>p.sev === 'error') ? 'fail' : np.length ? 'warn' : 'pass';
		aw2._cur = ''; aw2._tag = '';
		aw2.ui();
		return res;
	},
	async runAll() {
		for (let n in aw2.scenarios) await aw2.run(n);
		return aw2.results;
	},
	// #endregion

	// #region REPORT / UI
	text(parseHtml = false) {
		let L = [], ver = typeof helperStrVer !== 'undefined' ? helperStrVer : '?',
			bld = typeof helperBuildNum !== 'undefined' ? ' build ' + helperBuildNum : '';
		L.push(`aw2 | Object Hub ${ver}${bld} | ${location.search || '?'} | ${navigator.userAgent}`);
		for (let n in aw2.results) {
			let r = aw2.results[n];
			L.push(`[${r.status.toUpperCase()}] ${n} (проблем: ${r.problems || 0})`);
			r.log.filter(x=>!x.ok).forEach(x=>L.push(`    шаг ${x.i}: ${x.msg}`));
		}
		let ps = aw2.problems.slice().sort((a, b)=>(a.sev === 'error' ? 0 : 1) - (b.sev === 'error' ? 0 : 1));
		L.push(`--- проблемы: ${ps.length} ---`);
		ps.forEach(p=>L.push(`[${p.sev}] ${p.kind} x${p.n}  ${p.msg}` +
			(p.tags.length ? `  {${p.tags.slice(0, 12).join(',')}${p.tags.length > 12 ? ',+' + (p.tags.length - 12) : ''}}` : '') +
			(p.ctx ? `  (${p.ctx})` : '') + (p.at ? `  @${p.at}` : '')));
		let w = aw2.reqs.filter(q=>q.method !== 'GET');
		L.push(`--- запросы: ${aw2.reqs.length}, упало: ${aw2.reqs.filter(q=>q.status === 'fail').length}, не-GET: ${w.length} ---`);
		w.slice(0, 20).forEach(q=>L.push(`    ${q.method} ${q.url} ${q.status}`));
		if (parseHtml)
			return L.join('<br>');
		return L.join('\n');
	},
	// сравнение версий: j = aw2.json() с 0.99.1, потом aw2.diff(j) на 0.99.2
	json: ()=>JSON.stringify(aw2.problems.map(p=>p.kind + '|' + p.msg)),
	diff(prev) {
		let a = typeof prev === 'string' ? JSON.parse(prev) : prev, now = aw2.problems.map(p=>p.kind + '|' + p.msg);
		return {new: now.filter(x=>a.indexOf(x) === -1), fixed: a.filter(x=>now.indexOf(x) === -1)};
	},
	copy() {
		let t = aw2.text();
		let old = ()=>{
			let a = document.createElement('textarea');
			a.value = t; a.setAttribute('style', 'position:fixed;opacity:0');
			document.body.appendChild(a); a.select();
			try { document.execCommand('copy'); } catch (e) {}
			document.body.removeChild(a);
		};
		if (navigator.clipboard && navigator.clipboard.writeText) navigator.clipboard.writeText(t).catch(old);
		else old();
	},

	h: s=>String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;'),
	// панель живёт вне GHE: свой div, не X10-окно и без data-trans (аудит её пропускает)
	ui() {
		let box = document.getElementById('aw2-ui');
		if (!box) {
			if (!document.body) return;
			box = document.createElement('div');
			box.id = 'aw2-ui';
			box.setAttribute('style', 'position:fixed;right:8px;bottom:8px;z-index:2147483647;width:340px;max-height:60vh;' +
				'overflow:auto;background:#111;color:#ddd;font:12px monospace;border:1px solid #666;padding:6px;text-align:left');
			document.body.appendChild(box);
		}
		let col = {pass: '#4c4', fail: '#f55', warn: '#fc3', run: '#8af'},
			b = (t, c)=>`<button style="font:12px monospace;margin:1px" onclick="${c}">${t}</button>`,
			h = b('RUN ALL', 'aw2.runAll()') + b('COPY', 'aw2.copy()') + b('SHOW', '_.win.open(`TESTS`, aw2.text(true))') + b('CLEAR', 'aw2.clear()') + b('X', "aw2.close()") +
				`<div>problems: ${aw2.problems.length}, req: ${aw2.reqs.length}, pending: ${aw2.pending}</div><table style="width:100%">`;
		for (let n in aw2.scenarios) {
			let r = aw2.results[n], st = r ? r.status : '-';
			h += `<tr><td>${aw2.h(n)}</td><td style="color:${col[st] || '#888'}">${st}</td><td>${b('run', `aw2.run('${n}')`)}</td></tr>`;
		}
		box.innerHTML = h + '</table>';
	},
	open() { aw2.hook(); aw2.ui(); },
	close() {
		let box = document.getElementById('aw2-ui');
		if (box) box.parentNode.removeChild(box);
	}
	// #endregion
};

// #region BUILT-IN SCENARIOS (гостевые, read-only: ничего не пишут)
// audit текущей страницы
aw2.register('audit-page', [{settle: true}, {audit: true}]);

// каждый язык подряд: lang.replace + audit текущей страницы; потом возврат языка
aw2.register('lang-sweep', [{call: async a=>{
	if (!a.hasLang()) return false;
	let snap = _.lang.main, langs = a.cfg.langs || (window.langNames ? Object.keys(langNames) : []);
	for (let l of langs) {
		a._tag = 'lang:' + l;
		try { await a.setLang(l); } catch (e) { a.report('lang-load', `${l}: ${e && e.message}`, 'error'); continue; }
		a.audit();
	}
	a._tag = '';
	_.lang.main = snap;
	a.retranslate();
}}]);

// кнопки шапки по их data-trans: настоящие клики по настоящим onclick
aw2.register('header-nav', [{call: async a=>{
	let keys = [];
	a.findAll({css: '.headbtn[data-trans]'}).forEach(e=>{
		let k = e.getAttribute('data-trans');
		if (keys.indexOf(k) === -1) keys.push(k);
	});
	if (!keys.length) return false;
	for (let k of keys) {
		a._tag = 'nav:' + k;
		let el = a.find({css: `.headbtn[data-trans="${a.esc(k)}"]`});
		if (!el) { a.report('nav-lost', k, 'warn'); continue; }
		if (a.denied(el)) continue;
		a.actor(el).click();
		await a.settle();
		a.audit();
	}
	a._tag = '';
}}]);

// все роуты без динамических сегментов (кроме denyRoute), потом возврат на исходный URL
aw2.register('route-sweep', [{call: async a=>{
	let orig = location.search, list = a.routes().filter(r=>!a.cfg.denyRoute.test(r));
	for (let r of list) {
		a._tag = 'route:' + r;
		a.go(r);
		await a.settle();
		a.audit();
	}
	a._tag = '';
	history.replaceState(null, null, orig || location.pathname);
	a.go(orig.replace('?', ''));
}}]);
// #endregion

aw2.hook();
console.log('aw2 готов: aw2.open() | aw2.run("audit-page") | aw2.runAll() | copy(aw2.text())');
