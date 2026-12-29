(function () {
  'use strict';
  if (window.__cx) return;

  var pendingAction = null;
  var captchaBusy = false;
  var captchaTried = Object.create(null);
  var captchaSolvedKeys = Object.create(null);
  var captchaAttempts = 0;
  var captchaLastSeen = 0;
  var lastCaptchaError = '';

  // 生产环境里 helper 运行在 WKContentWorld 隔离世界。页面世界里的
  // submitForm / getTheNextQuestion / UEditor 等需要通过原生桥调用；
  // 本地 Playwright 测试直接注入页面世界时没有这个桥，继续走直连回退。
  var nativePageHandler = null;
  try {
    nativePageHandler = window.webkit &&
      window.webkit.messageHandlers &&
      window.webkit.messageHandlers.cxPage;
  } catch (e) {}

  function hasNativePageBridge() {
    return !!(nativePageHandler && typeof nativePageHandler.postMessage === 'function');
  }

  function nativePageCall(action, args) {
    if (!hasNativePageBridge()) return Promise.reject(new Error('native bridge unavailable'));
    return Promise.resolve(nativePageHandler.postMessage({
      action: action,
      args: args || {}
    }));
  }

  function parseNativeResult(res) {
    if (res && typeof res === 'object') return res;
    try { return JSON.parse(str(res)); } catch (e) {
      return { ok: false, error: '页面桥返回解析失败' };
    }
  }

  function pageHasFunction(name) {
    if (hasNativePageBridge()) return true;
    try { return typeof window[name] === 'function'; } catch (e) { return false; }
  }

  function pageProbe() {
    if (!hasNativePageBridge()) {
      return Promise.resolve({
        submitOnce: !!window.submitOnce,
        submit: typeof window.submitForm === 'function',
        next: typeof window.getTheNextQuestion === 'function'
      });
    }
    return nativePageCall('probe', {}).then(parseNativeResult).catch(function () { return {}; });
  }

  function pageSubmit(mobile, callback) {
    var done = false;
    function finish(value) {
      if (done) return;
      done = true;
      callback(parseNativeResult(value));
    }
    if (hasNativePageBridge()) {
      nativePageCall('submit', { mobile: !!mobile }).then(finish, function (e) {
        finish({ ok: false, error: str(e) });
      });
      return;
    }
    try {
      if (typeof window.submitForm !== 'function') {
        finish({ ok: false, error: '页面没有 submitForm，保存失败' });
        return;
      }
      if (mobile) {
        window.submitForm(true, function (data) {
          finish({ ok: true, value: data ? str(data) : 'saved' });
        }, false);
      } else {
        window.submitForm(true, false, function (data) {
          finish({ ok: true, value: data ? str(data) : 'saved' });
        });
      }
    } catch (e) {
      finish({ ok: false, error: str(e) });
    }
  }

  function pageNext(mobile, element, callback) {
    var done = false;
    function finish(value) {
      if (done) return;
      done = true;
      callback(parseNativeResult(value));
    }
    if (hasNativePageBridge()) {
      var nextId = element && element.id ? str(element.id) : '';
      nativePageCall('next', { mobile: !!mobile, nextId: nextId }).then(finish, function (e) {
        finish({ ok: false, error: str(e) });
      });
      return;
    }
    try {
      if (typeof window.getTheNextQuestion !== 'function') {
        finish({ ok: false, error: '页面没有 getTheNextQuestion' });
        return;
      }
      if (mobile) {
        var el = element && document.documentElement.contains(element) ? element : mobileNextElement();
        if (!el) {
          finish({ ok: false, error: '手机页面没有找到下一题按钮' });
          return;
        }
        window.getTheNextQuestion(el, 1);
      } else {
        window.getTheNextQuestion(1);
      }
      finish({ ok: true });
    } catch (e) {
      finish({ ok: false, error: str(e) });
    }
  }

  function str(v) {
    return v === null || v === undefined ? '' : String(v);
  }

  function clean(s) {
    return str(s).replace(/\s+/g, ' ').trim();
  }

  function inputValue(sel) {
    var el = document.querySelector(sel);
    return el ? str(el.value) : '';
  }

  function fireInput(el) {
    if (!el) return;
    try {
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    } catch (e) {}
  }

  function isVisible(el) {
    if (!el) return false;
    try {
      var s = getComputedStyle(el);
      if (s.display === 'none' || s.visibility === 'hidden' || s.opacity === '0') return false;
    } catch (e) {}
    var r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0;
  }

  function readQid() {
    var el = document.querySelector('#questionId');
    if (el && str(el.value)) return str(el.value);
    var all = document.querySelectorAll('input[name="questionId"]');
    for (var i = 0; i < all.length; i++) {
      if (str(all[i].value)) return str(all[i].value);
    }
    return '';
  }

  function isMobilePage() {
    if (document.querySelector('.answerMain.questionWrap, .allAnswerList.questionWrap')) return true;
    if (document.querySelector('input[name="isphone"][value="true"]')) return true;
    if (document.querySelector('.answerProgress')) return true;
    return false;
  }

  function questionContainer(qid) {
    var wraps = document.querySelectorAll('.answerMain.questionWrap, .allAnswerList.questionWrap');
    for (var i = 0; i < wraps.length; i++) {
      if (str(wraps[i].getAttribute('data')) === str(qid)) return wraps[i];
      var inp = wraps[i].querySelector('input[name="questionId"]');
      if (inp && str(inp.value) === str(qid)) return wraps[i];
    }
    if (wraps.length === 1) return wraps[0];
    return document.querySelector('.answerMain.questionWrap, .allAnswerList.questionWrap, .questionLi, .noSplitBx, .questionBox') || document.body;
  }

  function mobileNextElement() {
    var el = document.querySelector('#nextQuestion');
    if (el && isVisible(el)) return el;
    var els = document.querySelectorAll('a,button');
    for (var i = 0; i < els.length; i++) {
      var txt = clean(els[i].innerText);
      if ((txt === '下一题' || txt === '下一題') && isVisible(els[i])) return els[i];
    }
    return null;
  }

  function hasVerifyOverlay() {
    var els = document.querySelectorAll('iframe.sf-box, iframe[src*="antispiderShowVerify"], .sf-box');
    for (var i = 0; i < els.length; i++) {
      if (isVisible(els[i])) return true;
    }
    return false;
  }

  function pageState() {
    var u = new URL(location.href);
    var qid = readQid();
    var qtype = -1;
    var typeName = '';
    if (qid) {
      var t = document.querySelector('input[name="type' + qid + '"]');
      var n = document.querySelector('input[name="typeName' + qid + '"]');
      if (t) qtype = parseInt(t.value, 10);
      if (n) typeName = str(n.value);
    }
    if (isNaN(qtype)) qtype = -1;

    var startRaw = u.searchParams.get('start');
    if (startRaw === null) {
      var hiddenStart = inputValue('#start');
      if (hiddenStart !== '') startRaw = hiddenStart;
    }
    var startVal = startRaw === null ? -1 : parseInt(startRaw, 10);
    if (isNaN(startVal)) startVal = -1;

    var progress = document.querySelector('.answerProgress');
    var progressLabel = progress ? (str(progress.getAttribute('aria-label')) || clean(progress.innerText)) : '';
    if (startVal < 0 && progressLabel) {
      var pm = /(?:当前第\s*|第\s*)(\d+)\s*题/.exec(progressLabel);
      if (pm) startVal = Math.max(0, parseInt(pm[1], 10) - 1);
    }

    var total = document.querySelectorAll('.topicNumber_list li[data-asq]').length;
    if (!total && progressLabel) {
      var tm = /共\s*(\d+)\s*题/.exec(progressLabel);
      if (tm) total = parseInt(tm[1], 10);
    }

    var hasNext = false;
    var nextBtn = document.querySelector('#nextQuestion');
    if (nextBtn && isVisible(nextBtn)) hasNext = true;
    if (!hasNext) {
      try {
        var els = document.querySelectorAll('a,button');
        for (var i = 0; i < els.length; i++) {
          var txt = (els[i].innerText || '').trim();
          if (txt === '下一题' && els[i].offsetParent !== null) {
            hasNext = true;
            break;
          }
        }
      } catch (e) {}
    }

    var body = document.body ? (document.body.innerText || '') : '';
    return {
      url: u.toString(),
      title: document.title,
      mobile: isMobilePage(),
      qid: qid,
      qtype: qtype,
      typeName: typeName,
      start: startVal,
      total: total,
      hasNext: hasNext,
      answeredView: inputValue('#answeredView'),
      viewParam: str(u.searchParams.get('answeredView')),
      isAnswered: inputValue('#isAnswered'),
      selftestMode: inputValue('#selftestMode'),
      timeOver: inputValue('#timeOver'),
      captchaPresent: hasVerifyOverlay() || (isVisible(document.querySelector('#cx_imgBg'))),
      bodyText: body.replace(/\s+/g, ' ').slice(0, 250)
    };
  }

  function fetchWithTimeout(url, options, ms) {
    var controller = new AbortController();
    var timer = setTimeout(function () { controller.abort(); }, ms);
    var merged = {};
    for (var k in (options || {})) merged[k] = options[k];
    merged.signal = controller.signal;
    return fetch(url, merged).then(function (r) {
      clearTimeout(timer);
      return r;
    }, function (e) {
      clearTimeout(timer);
      throw e;
    });
  }

  function normLetter(raw) {
    var s = clean(raw).replace(/^[（(]+|[.、：:）)\s]+$/g, '');
    var m = s.match(/[A-Za-z]/);
    return m ? m[0].toUpperCase() : s;
  }

  function mobileOptionElements(container) {
    var list = Array.prototype.slice.call(container.querySelectorAll('.singleChoice, .mulChoice, .trueOrFalse'));
    if (!list.length) {
      list = Array.prototype.slice.call(container.querySelectorAll('.answerList'));
    }
    var out = [];
    for (var i = 0; i < list.length; i++) {
      var el = list[i];
      if (out.indexOf(el) >= 0) continue;
      var nested = false;
      for (var j = 0; j < list.length; j++) {
        if (list[j] !== el && el.contains(list[j])) { nested = true; break; }
      }
      if (!nested) out.push(el);
    }
    return out;
  }

  function mobileOptionInfo(el, i) {
    var noEl = el.querySelector('.No');
    var letter = normLetter(noEl ? noEl.innerText : '');
    if (!letter) letter = String.fromCharCode(65 + i);
    var info = el.querySelector('.answerInfo');
    var text = info ? clean(info.innerText || info.textContent) : '';
    if (!text) {
      var clone = el.cloneNode(true);
      Array.prototype.forEach.call(clone.querySelectorAll('.No'), function (e) { e.remove(); });
      text = clean(clone.innerText || clone.textContent);
    }
    var value = str(el.getAttribute('name'));
    if (!value) {
      var dataEl = el.querySelector('input[name], .addChoice[data], .addMultipleChoice[data]');
      if (dataEl) value = str(dataEl.getAttribute('name') || dataEl.getAttribute('data') || dataEl.value || '');
    }
    if (!value) value = letter;
    return { el: el, index: i, letter: letter, value: value, text: text };
  }

  function mobileOptions(container) {
    var els = mobileOptionElements(container);
    var out = [];
    for (var i = 0; i < els.length; i++) out.push(mobileOptionInfo(els[i], i));
    return out;
  }

  function mobileEditorHandles(container) {
    container = container || document.body;
    var items = Array.prototype.slice.call(container.querySelectorAll('.editorItem'));
    var handles = [];
    if (items.length) {
      for (var i = 0; i < items.length; i++) {
        var attr = items[i].getAttribute('data-editorindex');
        if (attr === null) attr = items[i].getAttribute('data-editorIndex');
        var idx = parseInt(str(attr), 10);
        if (isNaN(idx)) idx = i;
        handles.push({ id: 'ed:' + idx, kind: 'ueditor', index: idx, el: items[i] });
      }
      return handles;
    }
    var tas = Array.prototype.slice.call(container.querySelectorAll('textarea.blanktextarea'));
    if (!tas.length) {
      Array.prototype.forEach.call(container.querySelectorAll('textarea'), function (ta) {
        if (isVisible(ta)) tas.push(ta);
      });
    }
    for (var j = 0; j < tas.length; j++) {
      var id = str(tas[j].id) || ('pos' + j);
      handles.push({ id: 'ta:' + id, kind: 'textarea', index: j, el: tas[j] });
    }
    return handles;
  }

  function editorInstance(handle) {
    if (!handle || handle.kind !== 'ueditor') return null;
    if (!window.editors) return null;
    var inst = window.editors[handle.index];
    if (!inst) return null;
    return inst.ueditor || inst;
  }

  function findMobileEditorHandle(qid, id) {
    var handles = mobileEditorHandles(questionContainer(qid));
    for (var i = 0; i < handles.length; i++) {
      if (handles[i].id === id) return handles[i];
    }
    if (String(id).indexOf('ed:') === 0) {
      var idx = parseInt(String(id).slice(3), 10);
      if (!isNaN(idx)) return { id: 'ed:' + idx, kind: 'ueditor', index: idx, el: null };
    }
    return null;
  }

  function stripHtml(html) {
    var d = document.createElement('div');
    d.innerHTML = str(html);
    return str(d.innerText || d.textContent || '');
  }

  function setMobileEditor(ed, html) {
    ed.setContent(str(html));
    if (typeof ed.sync === 'function') ed.sync();
    if (typeof ed.fireEvent === 'function') {
      try { ed.fireEvent('contentChange'); } catch (e) {}
    }
    if (typeof window.synFormAnswer === 'function') {
      try { window.synFormAnswer(ed); } catch (e) {}
    }
    if (typeof ed.sync === 'function') ed.sync();
    var txt = '';
    if (typeof ed.getContentTxt === 'function') txt = str(ed.getContentTxt());
    else if (typeof ed.getContent === 'function') txt = stripHtml(ed.getContent());
    return txt;
  }

  function writeEditorValue(editorId, html, sync) {
    if (hasNativePageBridge()) {
      return nativePageCall('editor', {
        editorId: str(editorId), html: str(html), sync: !!sync
      }).then(parseNativeResult).catch(function (e) {
        return { ok: false, error: str(e) };
      });
    }
    try {
      if (editorId.indexOf('ed:') === 0) {
        var idx = parseInt(editorId.slice(3), 10);
        if (isNaN(idx) || !window.editors || !window.editors[idx]) {
          return Promise.resolve({ ok: false, error: '找不到编辑器：' + editorId });
        }
        var inst = window.editors[idx];
        var ed = inst.ueditor || inst;
        if (!ed) return Promise.resolve({ ok: false, error: '找不到编辑器：' + editorId });
        if (sync) return Promise.resolve({ ok: true, text: setMobileEditor(ed, html) });
        ed.setContent(str(html));
        return Promise.resolve({ ok: true });
      }
      if (!window.UE || typeof window.UE.getEditor !== 'function') {
        return Promise.resolve({ ok: false, error: '页面编辑器（UEditor）尚未加载' });
      }
      var ed2 = window.UE.getEditor(editorId);
      if (!ed2) return Promise.resolve({ ok: false, error: '找不到编辑器：' + editorId });
      ed2.setContent(str(html));
      if (!sync) return Promise.resolve({ ok: true });
      if (typeof ed2.sync === 'function') ed2.sync();
      var txt = typeof ed2.getContentTxt === 'function' ? ed2.getContentTxt() : '';
      return Promise.resolve({ ok: true, text: str(txt) });
    } catch (e) {
      return Promise.resolve({ ok: false, error: str(e) });
    }
  }

  async function readQuestion() {
    var st = pageState();
    if (!st.qid) {
      return JSON.stringify({
        ok: false,
        state: st,
        error: '当前页面不是学习通题目页',
        pageText: (document.body ? (document.body.innerText || '') : '')
          .replace(/\s+/g, ' ').slice(0, 500)
      });
    }

    var qid = st.qid;
    var qtype = st.qtype;
    var typeName = st.typeName;
    var mobile = st.mobile;

    function textOf(node) {
      var raw = node.innerText || node.textContent || '';
      var lines = raw.split(/\n+/).map(function (x) {
        return x.replace(/[ \t\u3000]+/g, ' ').trim();
      }).filter(Boolean);
      return lines.join('\n');
    }

    var container = mobile ? questionContainer(qid) : (
      document.querySelector('.questionLi') ||
      document.querySelector('.noSplitBx') ||
      document.querySelector('.questionBox') ||
      document.body
    );

    var text = '';
    try {
      var clone = container.cloneNode(true);
      var removeSel =
        'script,style,.edui-editor,.edui-toolbar,.eye_over,.eye_answer,.eye_answer_user,' +
        '.answerCard,.answer_card,.maskDiv,.popBottom,.nextDiv,.asFlagBtn,.markBook,.answerBottom,' +
        '.editorItem,.blanktextarea,.answerProgress,#nextQuestion';
      clone.querySelectorAll(removeSel).forEach(function (e) { e.remove(); });
      if (mobile) {
        clone.querySelectorAll('h3').forEach(function (e) { e.remove(); });
      }
      if ([0, 1, 3].indexOf(qtype) >= 0) {
        clone.querySelectorAll('.stem_answer,.answerList,.singleChoice,.mulChoice,.trueOrFalse').forEach(function (e) { e.remove(); });
      }
      var skip = {
        '上一题': 1, '下一题': 1, '标记': 1, '显示答案': 1, '隐藏答案': 1,
        '答案解析:': 1, '难易度:': 1, '我的答案:': 1, '正确答案:': 1,
        '重做': 1, '继续作答': 1
      };
      text = textOf(clone).split('\n').filter(function (line) {
        return !skip[line] && !/^难易度[:：]/.test(line);
      }).join('\n').slice(0, 12000);
    } catch (e) {
      text = clean(container.innerText || '').slice(0, 12000);
    }

    var options = [];
    if (mobile) {
      options = mobileOptions(container).map(function (o) {
        return { index: o.index, letter: o.letter, value: o.value, text: o.text };
      });
    } else {
      Array.prototype.forEach.call(
        document.querySelectorAll('.stem_answer .answerBg'),
        function (el, i) {
          var num = el.querySelector('.num_option');
          var dataEl = el.querySelector('.addChoice,.addMultipleChoice');
          options.push({
            index: i,
            letter: num ? clean(num.innerText) : String.fromCharCode(65 + i),
            value: dataEl ? str(dataEl.getAttribute('data')) : '',
            text: clean(el.innerText)
          });
        }
      );
    }

    var editors = [];
    if (mobile) {
      editors = mobileEditorHandles(container).map(function (h) { return h.id; });
    } else {
      Array.prototype.forEach.call(document.querySelectorAll('textarea'), function (el) {
        var id = str(el.id);
        if (!id) return;
        if (qtype === 2) {
          if (id.indexOf('answerEditor' + qid) === 0) editors.push(id);
        } else {
          if (id.indexOf('answer' + qid) === 0) editors.push(id);
        }
      });
    }

    var ref = null;
    if (st.selftestMode === '1') {
      try {
        var fu = new URL(location.href);
        fu.searchParams.set('answeredView', '1');
        fu.searchParams.set('start', String(st.start));
        var r = await fetchWithTimeout(fu.toString(), { credentials: 'include' }, 30000);
        if (r.status === 200) {
          var html = await r.text();
          var d = new DOMParser().parseFromString(html, 'text/html');
          var fqEl = d.querySelector('#questionId');
          var fq = fqEl ? str(fqEl.value) : '';
          if (fq !== qid) {
            ref = { status: r.status, error: '答案页题号不一致' };
          } else {
            var y = d.querySelector('.eye_over .yoursanswer');
            var myEls = [];
            Array.prototype.forEach.call(d.querySelectorAll('.eye_over .myanswer'), function (e) {
              var v = clean(e.innerText);
              if (v) myEls.push(v);
            });
            var lst = [];
            Array.prototype.forEach.call(
              d.querySelectorAll('.eye_answer .youranswer.fillvacancy'),
              function (li) {
                var v = clean(li.innerText)
                  .replace(/^第[一二三四五六七八九十百\d]+空[：:]\s*/, '');
                if (v) lst.push(v);
              }
            );
            var myEl = d.querySelector('.eye_over .myanswer');
            ref = {
              status: r.status,
              correct: y ? clean(y.innerText) : '',
              judge: y ? str(y.getAttribute('data')).trim() : '',
              list: lst,
              my: myEl ? clean(myEl.innerText) : '',
              mine: myEls
            };
          }
        } else {
          ref = { status: r.status, error: '答案页 HTTP ' + r.status };
        }
      } catch (e) {
        ref = { error: String(e) };
      }
    }

    return JSON.stringify({
      ok: true,
      state: st,
      mobile: mobile,
      qtype: qtype,
      typeName: typeName,
      text: text,
      options: options,
      editors: editors,
      ref: ref
    });
  }

  function editorIds() {
    var st = pageState();
    var ids = [];
    if (st.mobile) {
      ids = mobileEditorHandles(questionContainer(st.qid)).map(function (h) { return h.id; });
    } else {
      Array.prototype.forEach.call(document.querySelectorAll('textarea'), function (el) {
        var id = str(el.id);
        if (!id) return;
        if (st.qtype === 2) {
          if (id.indexOf('answerEditor' + st.qid) === 0) ids.push(id);
        } else {
          if (id.indexOf('answer' + st.qid) === 0) ids.push(id);
        }
      });
    }
    return JSON.stringify({ qid: st.qid, qtype: st.qtype, ids: ids });
  }

  function invokePending(p) {
    if (!p || pendingAction !== p) return;
    if (readQid() !== p.qid) {
      if (pendingAction === p) pendingAction = null;
      return;
    }
    var mobile = isMobilePage();
    var token = (p.token || 0) + 1;
    p.token = token;

    function done(res) {
      if (pendingAction !== p || p.token !== token) return;
      res = parseNativeResult(res);
      if (res && res.ok) {
        if (p.mode === 'save') {
          pendingAction = null;
          window.__cxHelperLastSave = res.value ? str(res.value) : 'saved';
        }
        return;
      }
      if (res && res.pending) {
        // 页面仍锁定或正在等待滑块验证，待验证码关闭后再重试同一个待办动作。
        return;
      }
      var msg = res && res.error ? str(res.error) : '页面操作失败';
      window.__cxHelperLastError = msg;
      if (p.mode === 'save') window.__cxHelperLastSave = 'error:' + msg;
      if (pendingAction === p) pendingAction = null;
    }

    if (p.mode === 'next') {
      var el = null;
      if (mobile) {
        el = p.element && document.documentElement.contains(p.element) ? p.element : mobileNextElement();
        if (!el) {
          window.__cxHelperLastError = '未找到下一题按钮';
          return;
        }
        p.element = el;
      }
      try { pageNext(mobile, el, done); } catch (e) { done({ ok: false, error: str(e) }); }
    } else {
      try { pageSubmit(mobile, done); } catch (e) { done({ ok: false, error: str(e) }); }
    }
  }

  function scheduleAction(mode, qid, element, delay) {
    var p = { qid: qid, mode: mode, element: element || null, retries: 0, at: Date.now() };
    pendingAction = p;
    var wait = Math.max(0, isFinite(Number(delay)) ? Number(delay) : 0);
    // 生产环境的页面桥会由原生转发；加入轻量随机延迟，避免固定节拍。
    if (hasNativePageBridge()) wait += 40 + Math.random() * 160;
    setTimeout(function () {
      try {
        invokePending(p);
      } catch (e) {
        window.__cxHelperLastError = String(e);
        if (pendingAction === p) pendingAction = null;
        if (mode === 'save') window.__cxHelperLastSave = 'error:' + String(e);
      }
    }, wait);
  }

  var captchaRetryBusy = false;

  async function retryPendingAfterCaptcha() {
    if (captchaRetryBusy) return;
    var p = pendingAction;
    if (!p) return;
    if (readQid() !== p.qid) {
      pendingAction = null;
      return;
    }
    if ((p.retries || 0) >= 4) {
      window.__cxHelperLastError = '验证码已解决，但自动重试次数过多';
      return;
    }
    p.retries = (p.retries || 0) + 1;
    var started = Date.now();
    captchaRetryBusy = true;
    try {
      while (pendingAction === p && readQid() === p.qid) {
        if (Date.now() - started > 15000) {
          window.__cxHelperLastError = '验证码后等待页面恢复超时';
          return;
        }
        var probe = await pageProbe();
        var blocked = !!probe.submitOnce || hasVerifyOverlay() || isVisible(document.querySelector('#cx_imgBg'));
        if (!blocked && isMobilePage() && p.mode === 'next') {
          var el = p.element && document.documentElement.contains(p.element) ? p.element : mobileNextElement();
          if (!el || el.disabled || el.classList.contains('disabled') || !isVisible(el)) blocked = true;
        }
        if (blocked) {
          await sleep(250);
          continue;
        }
        try {
          invokePending(p);
        } catch (e) {
          window.__cxHelperLastError = String(e);
        }
        return;
      }
      if (pendingAction === p && readQid() !== p.qid) pendingAction = null;
    } finally {
      captchaRetryBusy = false;
    }
  }

  function finishFill(qid, navigate, jumpMs, mobile, nextEl) {
    if (navigate) {
      scheduleAction('next', qid, mobile ? nextEl : null, jumpMs);
    } else {
      window.__cxHelperLastSave = '';
      scheduleAction('save', qid, null, jumpMs);
    }
  }

  function judgeChoice(options, wantTrue) {
    var pos = /^(对|正确|是|√|true|t|yes|y|1)$/i;
    var neg = /^(错|错误|否|×|x|false|f|no|n|0)$/i;
    for (var i = 0; i < options.length; i++) {
      var o = options[i];
      var texts = [o.letter, o.value, o.text];
      for (var j = 0; j < texts.length; j++) {
        var v = clean(texts[j]);
        if (wantTrue && pos.test(v)) return o;
        if (!wantTrue && neg.test(v)) return o;
      }
    }
    if (options.length === 2) return wantTrue ? options[0] : options[1];
    return null;
  }

  function markOnlyChoice(options, chosen) {
    for (var i = 0; i < options.length; i++) {
      options[i].el.classList.toggle('on', options[i] === chosen);
    }
  }

  function fillMobileSingle(qid, qtype, answer, container, navigate, mobile, nextEl, jumpMs) {
    var options = mobileOptions(container);
    if (!options.length) return JSON.stringify({ ok: false, error: '找不到手机端选项' });
    var chosen = null;
    if (qtype === 3) {
      var lower = clean(answer).toLowerCase();
      var wantTrue = lower === 'true' || lower === 't' || lower === '对' || lower === '正确' || lower === '√' || lower === '1';
      chosen = judgeChoice(options, wantTrue);
    } else {
      var letter = normLetter(answer);
      if (!letter) return JSON.stringify({ ok: false, error: '答案为空' });
      // 手机页面的选项顺序会被打乱：.No 是学生看到的字母，name 才是提交值。
      // 必须先按显示字母匹配，再退回按提交值匹配，避免把其他选项的 name 误当显示字母。
      for (var i = 0; i < options.length; i++) {
        if (normLetter(options[i].letter) === letter) {
          chosen = options[i];
          break;
        }
      }
      if (!chosen) {
        for (var iv = 0; iv < options.length; iv++) {
          if (normLetter(options[iv].value) === letter) {
            chosen = options[iv];
            break;
          }
        }
      }
      if (!chosen) {
        chosen = options.filter(function (o) { return clean(o.text).indexOf(letter) === 0; })[0] || null;
      }
    }
    if (!chosen) return JSON.stringify({ ok: false, error: '无法匹配手机端选项：' + answer });

    var inp = container.querySelector('#answer' + qid) ||
      document.querySelector('#answer' + qid) ||
      document.querySelector('input[name="answer' + qid + '"]');
    if (!inp) return JSON.stringify({ ok: false, error: '找不到手机端答案输入框 #answer' + qid });

    inp.value = str(chosen.value);
    markOnlyChoice(options, chosen);
    fireInput(inp);
    finishFill(qid, navigate, jumpMs, mobile, nextEl);
    return JSON.stringify({
      ok: true, qid: qid, qtype: qtype, answer: inp.value, display: chosen.letter, navigate: navigate
    });
  }

  function fillMobileMultiple(qid, answer, container, navigate, mobile, nextEl, jumpMs) {
    var options = mobileOptions(container);
    if (!options.length) return JSON.stringify({ ok: false, error: '找不到手机端选项' });
    var raw = answer.replace(/[^A-Za-z]/g, '').toUpperCase();
    var letters = [];
    for (var i = 0; i < raw.length; i++) if (letters.indexOf(raw[i]) < 0) letters.push(raw[i]);
    if (!letters.length) return JSON.stringify({ ok: false, error: '答案为空' });

    var chosen = [];
    for (var j = 0; j < letters.length; j++) {
      var letter = letters[j];
      var found = null;
      for (var k = 0; k < options.length; k++) {
        if (normLetter(options[k].letter) === letter) {
          found = options[k];
          break;
        }
      }
      if (!found) {
        for (var kv = 0; kv < options.length; kv++) {
          if (normLetter(options[kv].value) === letter) {
            found = options[kv];
            break;
          }
        }
      }
      if (!found) return JSON.stringify({ ok: false, error: '无法匹配手机端多选项：' + letter });
      chosen.push(found);
    }

    for (var m = 0; m < options.length; m++) {
      options[m].el.classList.toggle('on', chosen.indexOf(options[m]) >= 0);
    }
    var values = chosen.map(function (o) { return str(o.value); });
    var val = values.join('');
    var randomEl = document.querySelector('#randomOptions');
    if (randomEl && str(randomEl.value)) {
      val = val.split('').sort().join('');
    }
    var inp = container.querySelector('#answers' + qid) ||
      document.querySelector('#answers' + qid) ||
      document.querySelector('input[name="answers' + qid + '"]') ||
      container.querySelector('#answer' + qid) ||
      document.querySelector('#answer' + qid);
    if (!inp) return JSON.stringify({ ok: false, error: '找不到手机端答案输入框 #answers' + qid });
    inp.value = val;
    fireInput(inp);
    finishFill(qid, navigate, jumpMs, mobile, nextEl);
    return JSON.stringify({
      ok: true, qid: qid, qtype: 1, answer: val, display: letters.join(''), navigate: navigate
    });
  }

  async function fill(args) {
    args = args || {};
    var qid = str(args.qid);
    var qtype = Number(args.qtype);
    var answer = str(args.answer);
    var parts = Array.isArray(args.parts) ? args.parts : [];
    var navigate = !!args.navigate;
    var jumpMsValue = Math.max(0, isFinite(Number(args.jumpMs)) ? Number(args.jumpMs) : 80);
    var mobile = isMobilePage();

    if (readQid() !== qid) {
      return JSON.stringify({ ok: false, error: '题号已变化，请重新读取当前题' });
    }
    var avEl = document.querySelector('#answeredView');
    if ((avEl ? str(avEl.value) : '0') !== '0') {
      return JSON.stringify({ ok: false, error: '当前处于答案查看模式，请先在浏览器里返回作答界面' });
    }
    if (navigate && !pageHasFunction('getTheNextQuestion')) {
      return JSON.stringify({ ok: false, error: '页面没有 getTheNextQuestion，跳题失败' });
    }
    if (!navigate && !pageHasFunction('submitForm')) {
      return JSON.stringify({ ok: false, error: '页面没有 submitForm，保存失败' });
    }
    var nextEl = null;
    if (navigate && mobile) {
      nextEl = mobileNextElement();
      if (!nextEl) return JSON.stringify({ ok: false, error: '手机页面没有找到下一题按钮' });
    }

    var container = mobile ? questionContainer(qid) : document.body;

    if (qtype === 0 || qtype === 3) {
      if (mobile) {
        return fillMobileSingle(qid, qtype, answer, container, navigate, mobile, nextEl, jumpMsValue);
      }
      var inp = document.querySelector('#answer' + qid);
      if (!inp) return JSON.stringify({ ok: false, error: '找不到答案输入框' });
      var val = answer.trim();
      if (!val) return JSON.stringify({ ok: false, error: '答案为空' });
      inp.value = val;
      Array.prototype.forEach.call(document.querySelectorAll('.addChoice.choice' + qid), function (el) {
        el.classList.toggle('check_answer', str(el.getAttribute('data')) === val);
      });
      finishFill(qid, navigate, jumpMsValue, mobile, nextEl);
      return JSON.stringify({ ok: true, qid: qid, qtype: qtype, answer: val, navigate: navigate });
    }

    if (qtype === 1) {
      if (mobile) {
        return fillMobileMultiple(qid, answer, container, navigate, mobile, nextEl, jumpMsValue);
      }
      var inp2 = document.querySelector('#answer' + qid);
      if (!inp2) return JSON.stringify({ ok: false, error: '找不到答案输入框' });
      var val2 = answer.replace(/[^A-Za-z]/g, '').toUpperCase().split('').sort().join('');
      if (!val2) return JSON.stringify({ ok: false, error: '答案为空' });
      inp2.value = val2;
      Array.prototype.forEach.call(document.querySelectorAll('.addMultipleChoice.choice' + qid), function (el) {
        el.classList.toggle('check_answer_dx', val2.indexOf(str(el.getAttribute('data')).toUpperCase()) >= 0);
      });
      finishFill(qid, navigate, jumpMsValue, mobile, nextEl);
      return JSON.stringify({ ok: true, qid: qid, qtype: qtype, answer: val2, navigate: navigate });
    }

    var vals = parts.length ? parts : [answer];
    if (!vals.length || vals.some(function (v) { return !str(v).trim(); })) {
      return JSON.stringify({ ok: false, error: '答案为空' });
    }

    if (mobile) {
      var handles = mobileEditorHandles(container);
      if (handles.length !== vals.length) {
        return JSON.stringify({
          ok: false,
          error: '手机答题框数量不匹配，需要 ' + handles.length + ' 段，实际 ' + vals.length + ' 段',
          ids: handles.map(function (h) { return h.id; })
        });
      }
      var lengths = [];
      for (var i = 0; i < handles.length; i++) {
        var h = handles[i];
        if (h.kind === 'ueditor') {
          var out = await writeEditorValue(h.id, vals[i], true);
          if (!out.ok) {
            return JSON.stringify({ ok: false, error: out.error || ('手机编辑器尚未加载：' + h.id) });
          }
          var txt = str(out.text);
          if (!clean(txt)) return JSON.stringify({ ok: false, error: '写入后内容为空：' + h.id });
          lengths.push(clean(txt).length);
        } else {
          if (!h.el) return JSON.stringify({ ok: false, error: '找不到输入框：' + h.id });
          h.el.value = stripHtml(vals[i]);
          fireInput(h.el);
          if (!clean(h.el.value)) return JSON.stringify({ ok: false, error: '写入后内容为空：' + h.id });
          lengths.push(clean(h.el.value).length);
        }
      }
      finishFill(qid, navigate, jumpMsValue, mobile, nextEl);
      return JSON.stringify({
        ok: true, qid: qid, qtype: qtype, parts: vals.length, lengths: lengths, navigate: navigate
      });
    }

    var ids = [];
    Array.prototype.forEach.call(document.querySelectorAll('textarea'), function (el) {
      var id = str(el.id);
      if (!id) return;
      if (qtype === 2) {
        if (id.indexOf('answerEditor' + qid) === 0) ids.push(id);
      } else {
        if (id.indexOf('answer' + qid) === 0) ids.push(id);
      }
    });
    if (ids.length !== vals.length) {
      return JSON.stringify({
        ok: false,
        error: '答题框数量不匹配，需要 ' + ids.length + ' 段，实际 ' + vals.length + ' 段',
        ids: ids
      });
    }
    var lengths2 = [];
    for (var j = 0; j < ids.length; j++) {
      var out2 = await writeEditorValue(ids[j], vals[j], true);
      if (!out2.ok) {
        return JSON.stringify({ ok: false, error: out2.error || ('编辑器写入失败：' + ids[j]) });
      }
      var txt2 = str(out2.text);
      if (!txt2.trim()) {
        return JSON.stringify({ ok: false, error: '写入后内容为空：' + ids[j] });
      }
      lengths2.push(txt2.length);
    }
    finishFill(qid, navigate, jumpMsValue, mobile, nextEl);
    return JSON.stringify({
      ok: true, qid: qid, qtype: qtype, parts: vals.length, lengths: lengths2, navigate: navigate
    });
  }

  async function typeEditor(args) {
    args = args || {};
    var qid = str(args.qid);
    if (readQid() !== qid) {
      return JSON.stringify({ ok: false, error: '题号已变化，停止录入' });
    }
    var editorId = str(args.editorId);
    if (editorId.indexOf('ta:') === 0) {
      var h = findMobileEditorHandle(qid, editorId);
      if (!h) return JSON.stringify({ ok: false, error: '找不到编辑器：' + editorId });
      if (h.kind !== 'textarea' || !h.el) {
        return JSON.stringify({ ok: false, error: '找不到输入框：' + editorId });
      }
      h.el.value = stripHtml(args.html);
      fireInput(h.el);
      return JSON.stringify({ ok: true });
    }
    if (editorId.indexOf('ed:') === 0) {
      var hm = findMobileEditorHandle(qid, editorId);
      if (!hm) return JSON.stringify({ ok: false, error: '找不到编辑器：' + editorId });
    }
    var out = await writeEditorValue(editorId, args.html, false);
    if (!out.ok) {
      return JSON.stringify({ ok: false, error: out.error || ('找不到编辑器：' + editorId) });
    }
    return JSON.stringify({ ok: true });
  }

  function next(ms) {
    if (!pageHasFunction('getTheNextQuestion')) {
      return JSON.stringify({ ok: false, error: '页面没有 getTheNextQuestion' });
    }
    var mobile = isMobilePage();
    var el = null;
    if (mobile) {
      el = mobileNextElement();
      if (!el) return JSON.stringify({ ok: false, error: '手机页面没有找到下一题按钮' });
    }
    var delay = Math.max(0, isFinite(Number(ms)) ? Number(ms) : 80);
    scheduleAction('next', readQid(), el, delay);
    return JSON.stringify({ ok: true });
  }

  function sleep(ms) {
    return new Promise(function (resolve) { setTimeout(resolve, ms); });
  }

  function cssUrl(bgEl) {
    var image = '';
    try { image = getComputedStyle(bgEl).backgroundImage || ''; } catch (e) {}
    if (!image || image === 'none') image = str(bgEl.style.backgroundImage);
    var m = /url\(["']?([^"')]+)["']?\)/.exec(image);
    if (!m) return '';
    try { return new URL(m[1], location.href).href; } catch (e) { return m[1]; }
  }

  function smallImageUrl(bgEl) {
    var candidates = [];
    var img = bgEl.querySelector('.cx_imgBtn img');
    if (img && img.src) candidates.push(img.src);
    img = document.querySelector('.cx_imgBtn img');
    if (img && img.src) candidates.push(img.src);
    img = bgEl.querySelector('img.cx_imgDrag');
    if (img && img.src) candidates.push(img.src);
    img = document.querySelector('img.cx_imgDrag');
    if (img && img.src) candidates.push(img.src);
    var imgs = document.querySelectorAll('.u-captcha img, #cx_imgBg img');
    for (var i = 0; i < imgs.length; i++) {
      if (imgs[i].src) candidates.push(imgs[i].src);
    }
    return candidates.length ? candidates[0] : '';
  }

  function collectCaptcha() {
    var bg = document.querySelector('#cx_imgBg');
    var btn = document.querySelector('.cx_rightBtn');
    if (!bg || !btn || !isVisible(bg) || !isVisible(btn)) return null;
    var bgUrl = cssUrl(bg);
    var smallUrl = smallImageUrl(bg);
    if (!bgUrl || !smallUrl) return null;
    return { bg: bg, btn: btn, bgUrl: bgUrl, smallUrl: smallUrl, key: bgUrl + '|' + smallUrl };
  }

  function imagePixels(url) {
    return fetchWithTimeout(url, {
      cache: 'no-store', credentials: 'omit', mode: 'cors'
    }, 10000).then(function (r) {
      if (!r.ok) throw new Error('验证码图片加载失败 HTTP ' + r.status);
      return r.blob();
    }).then(function (blob) {
      var objectUrl = URL.createObjectURL(blob);
      return new Promise(function (resolve, reject) {
        var img = new Image();
        var timer = setTimeout(function () {
          reject(new Error('验证码图片解码超时'));
        }, 10000);
        img.onload = function () {
          clearTimeout(timer);
          try {
            var canvas = document.createElement('canvas');
            canvas.width = img.naturalWidth || img.width;
            canvas.height = img.naturalHeight || img.height;
            var ctx = canvas.getContext('2d', { willReadFrequently: true });
            ctx.drawImage(img, 0, 0);
            var image = ctx.getImageData(0, 0, canvas.width, canvas.height);
            URL.revokeObjectURL(objectUrl);
            resolve({ w: image.width, h: image.height, data: image.data });
          } catch (e) {
            URL.revokeObjectURL(objectUrl);
            reject(e);
          }
        };
        img.onerror = function () {
          clearTimeout(timer);
          URL.revokeObjectURL(objectUrl);
          reject(new Error('验证码图片解码失败'));
        };
        img.src = objectUrl;
      });
    });
  }

  function sobelMagnitude(bright, w, h) {
    var grad = new Float32Array(w * h);
    for (var y = 1; y < h - 1; y++) {
      for (var x = 1; x < w - 1; x++) {
        var i = y * w + x;
        var gx =
          -bright[i - w - 1] - 2 * bright[i - 1] - bright[i + w - 1] +
          bright[i - w + 1] + 2 * bright[i + 1] + bright[i + w + 1];
        var gy =
          -bright[i - w - 1] - 2 * bright[i - w] - bright[i - w + 1] +
          bright[i + w - 1] + 2 * bright[i + w] + bright[i + w + 1];
        grad[i] = Math.sqrt(gx * gx + gy * gy);
      }
    }
    return grad;
  }

  function boxMean(arr, w, h, r) {
    var ii = new Float64Array((w + 1) * (h + 1));
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        ii[(y + 1) * (w + 1) + (x + 1)] =
          arr[y * w + x] +
          ii[y * (w + 1) + (x + 1)] +
          ii[(y + 1) * (w + 1) + x] -
          ii[y * (w + 1) + x];
      }
    }
    var out = new Float32Array(w * h);
    for (var yy = 0; yy < h; yy++) {
      for (var xx = 0; xx < w; xx++) {
        var x0 = Math.max(0, xx - r);
        var y0 = Math.max(0, yy - r);
        var x1 = Math.min(w - 1, xx + r);
        var y1 = Math.min(h - 1, yy + r);
        var sum =
          ii[(y1 + 1) * (w + 1) + (x1 + 1)] -
          ii[y0 * (w + 1) + (x1 + 1)] -
          ii[(y1 + 1) * (w + 1) + x0] +
          ii[y0 * (w + 1) + x0];
        out[yy * w + xx] = sum / ((x1 - x0 + 1) * (y1 - y0 + 1));
      }
    }
    return out;
  }

  function matchChaoxing(bg, small, options) {
    options = options || {};
    var flatPenalty = Number(options.flatPenalty) || 6;
    var radius = options.radius != null ? Number(options.radius) : 3;
    var sw = small.w;
    var sh = small.h;
    var minX = Infinity, minY = Infinity, maxX = -1, maxY = -1;
    for (var y = 0; y < sh; y++) {
      for (var x = 0; x < sw; x++) {
        if (small.data[(y * sw + x) * 4 + 3] > 128) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX < 0) throw new Error('拼图块图片没有不透明像素');
    var pw = maxX - minX + 1;
    var ph = maxY - minY + 1;
    var mask = new Uint8Array(pw * ph);
    for (var my = 0; my < ph; my++) {
      for (var mx = 0; mx < pw; mx++) {
        mask[my * pw + mx] = small.data[((my + minY) * sw + (mx + minX)) * 4 + 3] > 128 ? 1 : 0;
      }
    }
    var boundary = [];
    for (var by = 0; by < ph; by++) {
      for (var bx = 0; bx < pw; bx++) {
        if (!mask[by * pw + bx]) continue;
        var left = bx > 0 && mask[by * pw + bx - 1];
        var right = bx < pw - 1 && mask[by * pw + bx + 1];
        var up = by > 0 && mask[(by - 1) * pw + bx];
        var down = by < ph - 1 && mask[(by + 1) * pw + bx];
        if (!(left && right && up && down)) boundary.push(by * pw + bx);
      }
    }
    if (!boundary.length) throw new Error('拼图块没有可用边界');

    var bw = bg.w;
    var bh = bg.h;
    var n = bw * bh;
    var bright = new Float32Array(n);
    for (var i = 0; i < n; i++) {
      var j = i * 4;
      bright[i] = 0.299 * bg.data[j] + 0.587 * bg.data[j + 1] + 0.114 * bg.data[j + 2];
    }
    var grad = sobelMagnitude(bright, bw, bh);
    var mean = boxMean(bright, bw, bh, radius);
    var sq = new Float32Array(n);
    for (var s = 0; s < n; s++) sq[s] = bright[s] * bright[s];
    var meanSq = boxMean(sq, bw, bh, radius);
    var std = new Float32Array(n);
    for (var t = 0; t < n; t++) std[t] = Math.sqrt(Math.max(0, meanSq[t] - mean[t] * mean[t]));

    var best = { x: -1, y: -1, score: -Infinity, edge: 0, flat: 0 };
    var boundaryCount = boundary.length;
    for (var cy = 0; cy <= bh - ph; cy++) {
      for (var cx = 0; cx <= bw - pw; cx++) {
        var edgeSum = 0;
        var flatSum = 0;
        for (var k = 0; k < boundaryCount; k++) {
          var p = boundary[k];
          var py = (p / pw) | 0;
          var px = p - py * pw;
          edgeSum += grad[(cy + py) * bw + (cx + px)];
          flatSum += std[(cy + py) * bw + (cx + px)];
        }
        var edge = edgeSum / boundaryCount;
        var flat = flatSum / boundaryCount;
        var score = edge - flatPenalty * flat;
        if (score > best.score) best = { x: cx, y: cy, score: score, edge: edge, flat: flat };
      }
    }
    var confidence = best.edge > 0 ? best.score / best.edge : 0;
    return {
      x: best.x,
      y: best.y,
      score: Number(best.score.toFixed(2)),
      edge: Number(best.edge.toFixed(2)),
      flat: Number(best.flat.toFixed(2)),
      confidence: Number(Math.max(0, Math.min(1, confidence)).toFixed(3)),
      piece: { minX: minX, minY: minY, maxX: maxX, maxY: maxY, w: pw, h: ph }
    };
  }

  function makeTouch(target, x, y, id) {
    var sx = window.pageXOffset || document.documentElement.scrollLeft || 0;
    var sy = window.pageYOffset || document.documentElement.scrollTop || 0;
    return {
      identifier: id, target: target,
      clientX: x, clientY: y,
      pageX: x + sx, pageY: y + sy,
      screenX: x, screenY: y,
      radiusX: 1, radiusY: 1, rotationAngle: 0, force: 1
    };
  }

  function fireTouch(target, type, touches, changed, id) {
    var ev;
    try {
      ev = new Event(type, { bubbles: true, cancelable: true, composed: true });
    } catch (e) {
      ev = document.createEvent('Event');
      ev.initEvent(type, true, true);
    }
    var touchList = touches.map(function (p) { return makeTouch(target, p.x, p.y, id); });
    var changedList = changed.map(function (p) { return makeTouch(target, p.x, p.y, id); });
    try {
      Object.defineProperty(ev, 'touches', { value: type === 'touchend' ? [] : touchList, configurable: true });
      Object.defineProperty(ev, 'targetTouches', { value: type === 'touchend' ? [] : touchList, configurable: true });
      Object.defineProperty(ev, 'changedTouches', { value: changedList, configurable: true });
    } catch (e) {}
    target.dispatchEvent(ev);
  }

  function fireMouse(target, type, x, y) {
    var ev = new MouseEvent(type, {
      bubbles: true, cancelable: true, view: window, detail: 1,
      clientX: x, clientY: y, screenX: x, screenY: y,
      button: 0, buttons: type === 'mouseup' ? 0 : 1
    });
    target.dispatchEvent(ev);
  }

  function captchaSuccessShown() {
    var el = document.querySelector('.cx_success');
    if (el && isVisible(el)) return true;
    var tip = document.querySelector('.cx_tip_text');
    return /验证通过|验证成功|success/i.test(clean(tip ? tip.innerText : ''));
  }

  function captchaErrorShown() {
    var el = document.querySelector('.cx_image_margin.cx_max_error');
    if (el && isVisible(el)) return true;
    var tip = document.querySelector('.cx_tip_text');
    return /验证失败|验证错误|请重试/.test(clean(tip ? tip.innerText : ''));
  }

  async function waitCaptchaOutcome(oldKey, timeout) {
    var started = Date.now();
    var goneSince = 0;
    while (Date.now() - started < timeout) {
      await sleep(180);
      if (captchaSuccessShown()) return 'success';
      if (captchaErrorShown()) return 'error';
      var c = collectCaptcha();
      if (!c) {
        if (!goneSince) goneSince = Date.now();
        if (Date.now() - goneSince > 600) return 'success';
      } else {
        goneSince = 0;
        if (c.key !== oldKey) return 'changed';
      }
    }
    return 'pending';
  }

  async function dragOnce(attempt, delta, id) {
    if (!attempt.el) return;
    var rect = attempt.el.getBoundingClientRect();
    var sx = rect.left + rect.width / 2;
    var sy = rect.top + rect.height / 2;
    var steps = Math.max(14, Math.min(30, Math.round(Math.abs(delta) / 8) + 8));
    if (attempt.kind === 'mouse') {
      fireMouse(attempt.el, 'mousedown', sx, sy);
      await sleep(36);
      for (var i = 1; i <= steps; i++) {
        var p = i / steps;
        var ease = 1 - Math.pow(1 - p, 3);
        var x = sx + delta * ease;
        var y = sy + Math.sin(p * Math.PI) * 1.5;
        fireMouse(document, 'mousemove', x, y);
        await sleep(12 + (i % 3) * 3);
      }
      await sleep(60);
      fireMouse(document, 'mouseup', sx + delta, sy);
    } else {
      fireTouch(attempt.el, 'touchstart', [{ x: sx, y: sy }], [{ x: sx, y: sy }], id);
      await sleep(36);
      for (var j = 1; j <= steps; j++) {
        var q = j / steps;
        var ease2 = 1 - Math.pow(1 - q, 3);
        var tx = sx + delta * ease2;
        var ty = sy + Math.sin(q * Math.PI) * 1.5;
        fireTouch(document, 'touchmove', [{ x: tx, y: ty }], [{ x: tx, y: ty }], id);
        await sleep(12 + (j % 3) * 3);
      }
      await sleep(60);
      fireTouch(document, 'touchend', [], [{ x: sx + delta, y: sy }], id);
    }
  }

  async function dragCaptcha(c, match, bgPixels) {
    var width = c.bg.clientWidth || bgPixels.w;
    var scale = width / bgPixels.w;
    var desired = (match.x - match.piece.minX) * scale;
    var maxLeft = Math.max(0, width - match.piece.w * scale);
    if (desired < 0) desired = 0;
    if (desired > maxLeft) desired = maxLeft;
    var targetHandle = desired + 8;
    var curLeft = parseFloat(c.btn.style.left);
    if (!isFinite(curLeft)) curLeft = 0;
    var delta = targetHandle - curLeft;

    var imgBtn = c.bg.querySelector('.cx_imgBtn') || document.querySelector('.cx_imgBtn');
    var touchDevice = ('ontouchstart' in window) || (navigator.maxTouchPoints > 0);
    var attempts;
    if (touchDevice) {
      // 超星滑块在手机浏览器里监听 .cx_imgBtn 的 touchstart；
      // 部分 WebView 也会把触摸转换成 .cx_rightBtn 的 mousedown，因此两种都尝试。
      attempts = [];
      if (imgBtn) attempts.push({ kind: 'touch', el: imgBtn });
      attempts.push({ kind: 'mouse', el: c.btn });
      attempts.push({ kind: 'touch', el: c.btn });
    } else {
      attempts = [{ kind: 'mouse', el: c.btn }];
      if (imgBtn) attempts.push({ kind: 'touch', el: imgBtn });
      attempts.push({ kind: 'touch', el: c.btn });
    }

    function leftOf(el) {
      if (!el) return 0;
      var value = parseFloat(el.style.left);
      return isFinite(value) ? value : 0;
    }

    var id = Date.now() + Math.floor(Math.random() * 1000);
    for (var i = 0; i < attempts.length; i++) {
      var beforeBtn = leftOf(c.btn);
      var beforeImg = leftOf(imgBtn);
      await dragOnce(attempts[i], delta, id);
      await sleep(180);
      var moved = Math.abs(leftOf(c.btn) - beforeBtn) >= 0.5 ||
        Math.abs(leftOf(imgBtn) - beforeImg) >= 0.5;
      if (!moved) continue;
      var outcome = await waitCaptchaOutcome(c.key, 5000);
      if (outcome === 'success') return { ok: true };
      return { ok: false, outcome: outcome };
    }
    return { ok: false, outcome: 'no-drag' };
  }

  function scheduleCaptchaRefresh(oldKey) {
    setTimeout(function () {
      var now = collectCaptcha();
      if (!now || now.key !== oldKey) return;
      var el = document.querySelector('.cx_refresh') || document.querySelector('.cx_tip_text');
      if (el) {
        try { el.click(); } catch (e) {}
      }
    }, 600);
  }

  async function maybeSolveCaptcha() {
    if (captchaBusy) return;
    var seen = collectCaptcha();
    if (!seen) {
      if (captchaAttempts && Date.now() - captchaLastSeen > 5000) {
        captchaAttempts = 0;
        captchaTried = Object.create(null);
        captchaSolvedKeys = Object.create(null);
      }
      return;
    }
    captchaLastSeen = Date.now();
    if (captchaAttempts >= 5) return;
    if (captchaSolvedKeys[seen.key] || captchaTried[seen.key]) return;

    captchaBusy = true;
    try {
      var images = await Promise.all([imagePixels(seen.bgUrl), imagePixels(seen.smallUrl)]);
      var match = matchChaoxing(images[0], images[1]);
      var current = collectCaptcha();
      if (!current || current.key !== seen.key) return;
      if (captchaSolvedKeys[seen.key] || captchaTried[seen.key]) return;
      captchaAttempts += 1;
      await requestCaptchaTrustPatch();
      var res = await dragCaptcha(current, match, images[0]);
      if (res && res.ok) {
        captchaSolvedKeys[seen.key] = true;
        captchaAttempts = 0;
        lastCaptchaError = '';
        notifyCaptchaSolved();
      } else {
        captchaTried[seen.key] = true;
        lastCaptchaError = res ? res.outcome : 'unknown';
        window.__cxHelperLastCaptchaError = lastCaptchaError;
        scheduleCaptchaRefresh(seen.key);
      }
    } catch (e) {
      lastCaptchaError = String(e && e.message ? e.message : e);
      window.__cxHelperLastCaptchaError = lastCaptchaError;
      captchaTried[seen.key] = true;
      scheduleCaptchaRefresh(seen.key);
    } finally {
      captchaBusy = false;
    }
  }

  function removeVerifyOverlay() {
    var iframes = document.querySelectorAll('iframe.sf-box');
    for (var i = 0; i < iframes.length; i++) {
      try { iframes[i].remove(); } catch (e) {}
    }
  }

  function handleCaptchaSolved() {
    var now = Date.now();
    if (now - (window.__cxHelperLastTopCaptchaAt || 0) < 1200) return;
    window.__cxHelperLastTopCaptchaAt = now;
    window.__cxHelperTopCaptchaSolved = (window.__cxHelperTopCaptchaSolved || 0) + 1;
    setTimeout(removeVerifyOverlay, 650);
    setTimeout(retryPendingAfterCaptcha, 1000);
  }

  function notifyCaptchaSolved() {
    window.__cxHelperCaptchaSolved = (window.__cxHelperCaptchaSolved || 0) + 1;
    window.__cxHelperCaptchaSolvedAt = Date.now();
    var closeMsg = { cmd: 'closeVerifyIframe' };
    if (hasNativePageBridge()) {
      // 隔离世界不再向页面广播自定义 postMessage，由原生桥通知顶层 helper。
      nativePageCall('captchaSolved', {}).catch(function () {});
    } else {
      var msg = { source: 'cx-helper', type: 'captcha-solved' };
      try {
        if (window.parent && window.parent !== window) window.parent.postMessage(msg, '*');
      } catch (e) {}
      try {
        if (window.top && window.top !== window && window.top !== window.parent) window.top.postMessage(msg, '*');
      } catch (e) {}
    }
    // closeVerifyIframe 是页面 safefilter 本来就认识的关闭协议，沿用它关闭遮罩。
    try {
      if (window.parent && window.parent !== window) window.parent.postMessage(closeMsg, '*');
    } catch (e) {}
    try {
      if (window.top && window.top !== window && window.top !== window.parent) window.top.postMessage(closeMsg, '*');
    } catch (e) {}
    if (window.parent === window) handleCaptchaSolved();
  }

  window.addEventListener('message', function (ev) {
    var data = ev && ev.data;
    if (data && typeof data === 'object' && data.source === 'cx-helper' && data.type === 'captcha-solved') {
      handleCaptchaSolved();
    }
  });

  // 滑块库会用 event.isTrusted 生成验证请求字段 t（真实事件 a / 合成事件 b）。
  // WKWebView 的脚本无法伪造 isTrusted，这里只修正滑块校验请求的 t 字段。
  function patchCaptchaTrust() {
    try {
      var jq = window.jQuery || window.$;
      if (!jq || !jq.ajax || jq.ajax.__cxTrustPatched) return;
      var orig = jq.ajax;
      var wrapped = function (url, options) {
        try {
          var settings = typeof url === 'string' ? options : url;
          if (settings && settings.data && typeof settings.data === 'object' &&
              settings.data.captchaId != null && settings.data.t) {
            settings.data.t = 'a';
          }
        } catch (e) {}
        return orig.apply(this, arguments);
      };
      for (var key in orig) {
        if (Object.prototype.hasOwnProperty.call(orig, key)) wrapped[key] = orig[key];
      }
      wrapped.__cxTrustPatched = true;
      jq.ajax = wrapped;
    } catch (e) {}
  }

  async function requestCaptchaTrustPatch() {
    if (hasNativePageBridge()) {
      try { await nativePageCall('captchaTrust', {}); } catch (e) {}
    } else {
      patchCaptchaTrust();
    }
  }

  function startCaptchaWatch() {
    if (!hasNativePageBridge()) {
      // 仅本地 Playwright 直连页面世界的回退路径会从启动时就打补丁。
      patchCaptchaTrust();
    }
    setTimeout(function () { maybeSolveCaptcha(); }, 650);
    setInterval(function () { maybeSolveCaptcha(); }, 800);
  }

  if (hasNativePageBridge()) {
    window.__cxHelperNativeCaptchaSolved = function () {
      handleCaptchaSolved();
      return JSON.stringify({ ok: true });
    };
  }

  window.__cx = {
    version: 1,
    stateJson: function () { return JSON.stringify(pageState()); },
    readJson: readQuestion,
    fill: fill,
    type: typeEditor,
    editorIds: editorIds,
    lastSave: function () { return window.__cxHelperLastSave || ''; },
    next: next,
    retry: function () {
      retryPendingAfterCaptcha();
      return JSON.stringify({ ok: true, pending: pendingAction ? pendingAction.mode : '' });
    },
    captchaJson: function () {
      var c = collectCaptcha();
      return JSON.stringify({
        present: !!c,
        busy: captchaBusy,
        attempts: captchaAttempts,
        lastError: lastCaptchaError,
        pending: pendingAction ? pendingAction.mode : '',
        solved: window.__cxHelperCaptchaSolved || 0
      });
    }
  };

  startCaptchaWatch();
})();
