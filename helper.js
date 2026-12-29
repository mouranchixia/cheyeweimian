(function () {
  'use strict';
  if (window.__cx) return;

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

  function pageState() {
    var u = new URL(location.href);
    var qid = inputValue('#questionId');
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
    var startVal = startRaw === null ? -1 : parseInt(startRaw, 10);
    if (isNaN(startVal)) startVal = -1;

    var total = document.querySelectorAll('.topicNumber_list li[data-asq]').length;
    var hasNext = false;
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

    var body = document.body ? (document.body.innerText || '') : '';
    return {
      url: u.toString(),
      title: document.title,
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

    function textOf(node) {
      var raw = node.innerText || node.textContent || '';
      var lines = raw.split(/\n+/).map(function (x) {
        return x.replace(/[ \t\u3000]+/g, ' ').trim();
      }).filter(Boolean);
      return lines.join('\n');
    }

    var container =
      document.querySelector('.questionLi') ||
      document.querySelector('.noSplitBx') ||
      document.querySelector('.questionBox') ||
      document.body;

    var text = '';
    try {
      var clone = container.cloneNode(true);
      var removeSel =
        'script,style,.edui-editor,.edui-toolbar,.eye_over,.eye_answer,.eye_answer_user,' +
        '.answerCard,.answer_card,.maskDiv,.popBottom,.nextDiv,.asFlagBtn,.markBook,.answerBottom';
      clone.querySelectorAll(removeSel).forEach(function (e) { e.remove(); });
      if ([0, 1, 3].indexOf(qtype) >= 0) {
        clone.querySelectorAll('.stem_answer').forEach(function (e) { e.remove(); });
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

    var editors = [];
    Array.prototype.forEach.call(document.querySelectorAll('textarea'), function (el) {
      var id = str(el.id);
      if (!id) return;
      if (qtype === 2) {
        if (id.indexOf('answerEditor' + qid) === 0) editors.push(id);
      } else {
        if (id.indexOf('answer' + qid) === 0) editors.push(id);
      }
    });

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
    Array.prototype.forEach.call(document.querySelectorAll('textarea'), function (el) {
      var id = str(el.id);
      if (!id) return;
      if (st.qtype === 2) {
        if (id.indexOf('answerEditor' + st.qid) === 0) ids.push(id);
      } else {
        if (id.indexOf('answer' + st.qid) === 0) ids.push(id);
      }
    });
    return JSON.stringify({ qid: st.qid, qtype: st.qtype, ids: ids });
  }

  function fill(args) {
    args = args || {};
    var qid = str(args.qid);
    var qtype = Number(args.qtype);
    var answer = str(args.answer);
    var parts = Array.isArray(args.parts) ? args.parts : [];
    var navigate = !!args.navigate;
    var jumpMsValue = Math.max(0, isFinite(Number(args.jumpMs)) ? Number(args.jumpMs) : 80);

    var curQidEl = document.querySelector('#questionId');
    var curQid = curQidEl ? str(curQidEl.value) : '';
    if (curQid !== qid) {
      return JSON.stringify({ ok: false, error: '题号已变化，请重新读取当前题' });
    }
    var avEl = document.querySelector('#answeredView');
    if ((avEl ? str(avEl.value) : '0') !== '0') {
      return JSON.stringify({ ok: false, error: '当前处于答案查看模式，请先在浏览器里返回作答界面' });
    }
    if (navigate && typeof getTheNextQuestion !== 'function') {
      return JSON.stringify({ ok: false, error: '页面没有 getTheNextQuestion，跳题失败' });
    }
    if (!navigate && typeof submitForm !== 'function') {
      return JSON.stringify({ ok: false, error: '页面没有 submitForm，保存失败' });
    }

    var finish = function () {
      if (navigate) {
        setTimeout(function () {
          try {
            getTheNextQuestion(1);
          } catch (e) {
            window.__cxHelperLastError = String(e);
          }
        }, jumpMsValue);
      } else {
        window.__cxHelperLastSave = '';
        setTimeout(function () {
          try {
            submitForm(true, false, function (data) {
              window.__cxHelperLastSave = data ? String(data) : 'saved';
            });
          } catch (e) {
            window.__cxHelperLastSave = 'error:' + String(e);
          }
        }, jumpMsValue);
      }
    };

    if (qtype === 0 || qtype === 3) {
      var inp = document.querySelector('#answer' + qid);
      if (!inp) return JSON.stringify({ ok: false, error: '找不到答案输入框' });
      var val = answer.trim();
      if (!val) return JSON.stringify({ ok: false, error: '答案为空' });
      inp.value = val;
      Array.prototype.forEach.call(document.querySelectorAll('.addChoice.choice' + qid), function (el) {
        el.classList.toggle('check_answer', str(el.getAttribute('data')) === val);
      });
      finish();
      return JSON.stringify({ ok: true, qid: qid, qtype: qtype, answer: val, navigate: navigate });
    }

    if (qtype === 1) {
      var inp2 = document.querySelector('#answer' + qid);
      if (!inp2) return JSON.stringify({ ok: false, error: '找不到答案输入框' });
      var val2 = answer.replace(/[^A-Za-z]/g, '').toUpperCase().split('').sort().join('');
      if (!val2) return JSON.stringify({ ok: false, error: '答案为空' });
      inp2.value = val2;
      Array.prototype.forEach.call(document.querySelectorAll('.addMultipleChoice.choice' + qid), function (el) {
        el.classList.toggle('check_answer_dx', val2.indexOf(str(el.getAttribute('data')).toUpperCase()) >= 0);
      });
      finish();
      return JSON.stringify({ ok: true, qid: qid, qtype: qtype, answer: val2, navigate: navigate });
    }

    var vals = parts.length ? parts : [answer];
    if (!vals.length || vals.some(function (v) { return !str(v).trim(); })) {
      return JSON.stringify({ ok: false, error: '答案为空' });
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
    if (!window.UE) {
      return JSON.stringify({ ok: false, error: '页面编辑器（UEditor）尚未加载' });
    }
    var lengths = [];
    for (var i = 0; i < ids.length; i++) {
      var ed = window.UE.getEditor(ids[i]);
      if (!ed) {
        return JSON.stringify({ ok: false, error: '找不到编辑器：' + ids[i] });
      }
      ed.setContent(vals[i]);
      ed.sync();
      var txt = ed.getContentTxt() || '';
      if (!txt.trim()) {
        return JSON.stringify({ ok: false, error: '写入后内容为空：' + ids[i] });
      }
      lengths.push(txt.length);
    }
    finish();
    return JSON.stringify({
      ok: true, qid: qid, qtype: qtype, parts: vals.length, lengths: lengths, navigate: navigate
    });
  }

  function typeEditor(args) {
    args = args || {};
    var qid = str(args.qid);
    var curQidEl = document.querySelector('#questionId');
    if ((curQidEl ? str(curQidEl.value) : '') !== qid) {
      return JSON.stringify({ ok: false, error: '题号已变化，停止录入' });
    }
    if (!window.UE) {
      return JSON.stringify({ ok: false, error: '页面编辑器（UEditor）尚未加载' });
    }
    var ed = window.UE.getEditor(str(args.editorId));
    if (!ed) {
      return JSON.stringify({ ok: false, error: '找不到编辑器：' + str(args.editorId) });
    }
    ed.setContent(str(args.html));
    return JSON.stringify({ ok: true });
  }

  function next(ms) {
    if (typeof getTheNextQuestion !== 'function') {
      return JSON.stringify({ ok: false, error: '页面没有 getTheNextQuestion' });
    }
    var delay = Math.max(0, isFinite(Number(ms)) ? Number(ms) : 80);
    setTimeout(function () {
      try {
        getTheNextQuestion(1);
      } catch (e) {
        window.__cxHelperLastError = String(e);
      }
    }, delay);
    return JSON.stringify({ ok: true });
  }

  window.__cx = {
    version: 1,
    stateJson: function () { return JSON.stringify(pageState()); },
    readJson: readQuestion,
    fill: fill,
    type: typeEditor,
    editorIds: editorIds,
    lastSave: function () { return window.__cxHelperLastSave || ''; },
    next: next
  };
})();
