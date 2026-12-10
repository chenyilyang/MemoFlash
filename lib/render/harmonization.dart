import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:memojourney/theme/app_theme.dart';

/// Visual-token harmonization for WebView card pages (adopted
/// 2026-10-29: structure/interaction stay template-led, visual
/// tokens are harmonized to the chrome style when they clash;
/// amended 2026-11-02 by Task 14: the user chose layout-level
/// beautification, so the block ALSO carries visible layout rules
/// — centered narrow column, padding, line-height, image
/// presentation, type-input, round sound buttons, cloze emphasis,
/// answer-comparison spacing. The amendment is CSS ONLY: no
/// element, attribute, text, or script in the input HTML is
/// modified, moved, removed, reordered, or hidden, and no JS is
/// injected, so template interactions keep working as designed.
///
/// [applyTokens] injects exactly one `<style>` block and touches
/// nothing else. The block sets only chrome visual/layout rules —
/// page/card background, text color, font, card radius, button
/// style, column layout, image/input/sound/cloze/answer
/// presentation — so it wins over conflicting template rules by
/// cascade order (it is injected after the template's own `<style>`
/// when a `<head>` exists), while every template interaction keeps
/// working as designed. Generic-control rules (`button`) and
/// app-owned class rules (`.memo-*`, `.cloze`) carry `!important`
/// (Task R7, approved strong unification), so they win over
/// template rules for those controls' visual properties — template
/// buttons render chrome-styled but keep working as designed.
/// Meaning-bearing template styles are never targeted: no rule
/// targets a template-specific class, and no rule sets a color on
/// `span` or any template span class, so e.g. a French template's
/// conjugation colors survive byte-identical.
///
/// Tokens (Draft E re-token, Task E7): the study card floats as a
/// rounded neumorphic wrap — page background [AppTheme.surface],
/// card background [AppTheme.card], card radius
/// [AppTheme.cardRadius] (26px), raisedLg neumorphic shadow
/// `10px 12px 24px rgba(166,174,189,0.58), -9px -9px 22px rgba(255,255,255,0.92)`
/// (never `!important`), text [AppTheme.ink900]; no gradient
/// anywhere. The font uses the documented system + CJK font stack.
/// Generic buttons use the dark capsule primary style
/// ([AppTheme.primaryButtonBottom], [AppTheme.primaryButtonText],
/// [AppTheme.primaryButtonBorder]); `.memo-sound` is a round
/// neumorphic button ([AppTheme.card], [AppTheme.ink800], raisedSm
/// shadow, hairline border); `.memo-type` uses an ink-series
/// border ([AppTheme.ink300]); `.cloze` and `.memo-type-correct`
/// use monochrome [AppTheme.ink900].
class Harmonization {
  Harmonization._();

  /// Returns [html] with the chrome visual-token style block
  /// injected. The input HTML is otherwise byte-identical apart
  /// from the insertion.
  static String applyTokens(String html) {
    final style = '<style data-memojourney-harmonization>'
        'html{background:${_hex(AppTheme.surface)};}'
        'body{background:${_hex(AppTheme.surface)};}'
        '.card{background:${_hex(AppTheme.card)};'
        'color:${_hex(AppTheme.ink900)};'
        "font-family:-apple-system,'PingFang SC','Noto Sans SC',"
        "'Helvetica Neue',sans-serif;"
        'border-radius:${_radius()};}'
        'button{background:${_hex(AppTheme.primaryButtonBottom)}!important;'
        'color:${_hex(AppTheme.primaryButtonText)}!important;'
        'border:1px solid ${_hex(AppTheme.primaryButtonBorder)}!important;'
        'border-radius:999px!important;'
        'padding:6px 16px!important;}'
        // Layout-level rules (Task 14, CSS only): centered narrow
        // column with breathing room, so plain templates stop
        // stacking fields edge-to-edge with no hierarchy.
        // Study-card wrap (2026-11-03 fix, user screenshot;
        // 2026-11-03 follow-up: explicit 16px inset on phones):
        // the whole body.card floats as one rounded card on the
        // surface page. width:calc(100% - 32px) + margin:auto gives
        // a real 16px side inset even below the 640px cap (plain
        // margin:auto collapses to 0 there); box-sizing keeps
        // the 16px side padding inside that width instead of
        // re-filling the viewport. Shadow is plain (no
        // !important), matching the carve-out: never
        // display/visibility, never span.
        'body.card{max-width:640px;width:calc(100% - 32px);'
        'margin:16px auto;box-sizing:border-box;'
        'padding:20px 16px;line-height:1.7;font-size:17px;'
        'box-shadow:10px 12px 24px rgba(166,174,189,0.58), '
        '-9px -9px 22px rgba(255,255,255,0.92);}'
        'img{max-width:100%;height:auto;border-radius:12px;'
        'display:block;margin:12px auto;}'
        '.memo-type{width:100%!important;box-sizing:border-box!important;'
        'padding:10px 14px!important;'
        'border:1.5px solid ${_hex(AppTheme.ink300)}!important;'
        'border-radius:12px!important;font-size:17px!important;'
        'margin:8px 0!important;}'
        // Round neumorphic sound button: overrides the generic dark
        // capsule button with card surface, ink-800 glyph, raisedSm
        // shadow, and hairline border. App-owned visual/shape rules
        // carry !important except display, which is never
        // strengthened (carve-out: never touch display/visibility).
        '.memo-sound{background:${_hex(AppTheme.card)}!important;'
        'color:${_hex(AppTheme.ink800)}!important;'
        'box-shadow:4px 4px 9px rgba(166,174,189,0.48), '
        '-4px -4px 9px rgba(255,255,255,0.9)!important;'
        'border:1px solid rgba(255,255,255,0.72)!important;'
        'width:36px!important;height:36px!important;'
        'border-radius:50%!important;'
        'padding:0!important;display:inline-flex;'
        'align-items:center!important;'
        'justify-content:center!important;font-size:16px!important;}'
        '.cloze{font-weight:bold!important;'
        'color:${_hex(AppTheme.ink900)}!important;}'
        '.memo-type-answer{display:block;margin:8px 0!important;}'
        '.memo-type-given{display:block;}'
        '.memo-type-correct{display:block;margin-top:4px!important;'
        'color:${_hex(AppTheme.ink900)}!important;}'
        '.memo-translate-btn{background:${_hex(AppTheme.card)}!important;'
        'color:${_hex(AppTheme.ink700)}!important;'
        'box-shadow:4px 4px 9px rgba(166,174,189,0.48), '
        '-4px -4px 9px rgba(255,255,255,0.9)!important;'
        'border:1px solid rgba(255,255,255,0.72)!important;'
        'border-radius:999px!important;'
        'padding:2px 9px!important;margin:4px 6px 2px 0!important;'
        'font-size:12px!important;line-height:1.4!important;}'
        '.memo-translate-btn[data-state="active"]{'
        'background:${_hex(AppTheme.primaryButtonBottom)}!important;'
        'color:${_hex(AppTheme.primaryButtonText)}!important;'
        'border:1px solid ${_hex(AppTheme.primaryButtonBorder)}!important;}'
        '.memo-translate-btn[data-state="loading"]{opacity:0.65!important;}'
        '.memo-translation{background:${_hex(AppTheme.surface)}!important;'
        'color:${_hex(AppTheme.ink900)}!important;'
        'border-radius:14px!important;padding:8px 12px!important;'
        'margin:6px 0 10px 0!important;font-size:14.5px!important;'
        'line-height:1.55!important;'
        'box-shadow:inset 2.5px 2.5px 6px rgba(167,175,190,0.52), '
        'inset -2.5px -2.5px 6px rgba(255,255,255,0.9)!important;'
        'border:1px solid rgba(255,255,255,0.65)!important;}'
        '.memo-translate-picker-label{font-size:12.5px!important;'
        'color:${_hex(AppTheme.ink500)}!important;margin-bottom:6px!important;}'
        '.memo-translate-choice{background:${_hex(AppTheme.card)}!important;'
        'color:${_hex(AppTheme.ink900)}!important;'
        'border:1px solid rgba(255,255,255,0.72)!important;'
        'border-radius:999px!important;padding:4px 10px!important;'
        'font-size:12px!important;margin:4px 6px 0 0!important;}'
        '</style>';
    final headClose = html.indexOf('</head>');
    if (headClose >= 0) {
      return html.substring(0, headClose) +
          style +
          html.substring(headClose);
    }
    final bodyMatch = RegExp(r'<body[^>]*>').firstMatch(html);
    if (bodyMatch != null) {
      return html.substring(0, bodyMatch.end) +
          style +
          html.substring(bodyMatch.end);
    }
    return style + html;
  }

  static String _hex(Color color) {
    final value = color.toARGB32().toRadixString(16).padLeft(8, '0');
    return '#${value.substring(2)}';
  }

  static String _radius() {
    final radius = AppTheme.cardRadius;
    final text = radius == radius.truncateToDouble()
        ? radius.toInt().toString()
        : radius.toString();
    return '${text}px';
  }

  /// Generates the idempotent JS injection script for sentence-level
  /// translation buttons and collapsible translation containers.
  ///
  /// Never wraps or rewrites original sentence nodes: buttons and translation
  /// containers are inserted as sibling elements with `data-mj-translate-owned`.
  static String translationInjectionScript({
    required String token,
    String? localeHint,
  }) {
    final encodedToken = jsonEncode(token);
    final encodedLocale = jsonEncode(localeHint ?? '');
    return r'''
(function(){
  var TOKEN=__MJ_TOKEN__;
  var LOCALE=__MJ_LOCALE__;
  var existing=window.__mjTranslate;
  if(existing&&existing.token===TOKEN){existing.scan();return;}
  if(existing&&existing.cleanup){existing.cleanup();}
  var BLOCK_SEL='p,div,li,td,th,blockquote,h1,h2,h3,h4,h5,h6,section,main,center';
  var EXCLUDE_SEL='[data-mj-translate-owned],.memo-sound,.memo-type,.memo-type-answer,.memo-type-given,[data-sound],button,input,textarea,select,script,style';
  var ABBR=/(?:^|\s)(?:e\.g|i\.e|etc|vs|dr|mr|mrs|ms|prof|sr|jr|st|no|fig|vol|al)\.$/i;
  var HAS_WORD=/[A-Za-z\u00C0-\u024F\u0400-\u04FF\u0600-\u06FF\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/;
  var entries={};
  var seq=0;
  var observer=null;
  var scanTimer=null;
  var suppressObserver=false;

  function postBridge(msg){
    try{
      if(window.MemoBridge&&window.MemoBridge.post){window.MemoBridge.post(msg);}
      else if(window.MemoBridgeChannel){window.MemoBridgeChannel.postMessage(JSON.stringify(msg));}
    }catch(_){}
  }

  function splitFallback(text){
    var out=[],buf='';
    for(var i=0;i<text.length;i++){
      var ch=text[i];
      buf+=ch;
      if(ch==='\u3002'||ch==='\uff01'||ch==='\uff1f'||ch==='\uff1b'){
        var t=buf.trim();if(t)out.push(t);buf='';continue;
      }
      if(ch==='.'||ch==='!'||ch==='?'){
        var prev=i>0?text[i-1]:'';
        var next=i+1<text.length?text[i+1]:'';
        if(ch==='.'&&prev>='0'&&prev<='9'&&next>='0'&&next<='9')continue;
        if(next==='.'||next==='!'||next==='?')continue;
        if(ch==='.'&&ABBR.test(buf))continue;
        if(!next||next===' '){
          var s=buf.trim();if(s)out.push(s);buf='';
        }
      }
    }
    var tail=buf.trim();if(tail)out.push(tail);
    return out;
  }

  function segmentSentences(text){
    var cleaned=text.replace(/\s+/g,' ').trim();
    if(!cleaned)return [];
    try{
      if(typeof Intl!=='undefined'&&typeof Intl.Segmenter==='function'){
        var seg=new Intl.Segmenter(LOCALE||undefined,{granularity:'sentence'});
        var res=[];
        var iter=seg.segment(cleaned);
        for(var item of iter){
          var s=item.segment.trim();
          if(s)res.push(s);
        }
        if(res.length>0)return res;
      }
    }catch(_){}
    return splitFallback(cleaned);
  }

  function extractCleanText(el){
    var clone=el.cloneNode(true);
    var excluded=clone.querySelectorAll(EXCLUDE_SEL);
    for(var i=0;i<excluded.length;i++){
      var n=excluded[i];
      if(n.parentNode)n.parentNode.removeChild(n);
    }
    var raw=clone.textContent||'';
    raw=raw.replace(/\[sound:[^\]]*\]/g,' ');
    raw=raw.replace(/\[\.\.\.\]|\[\u2026\]/g,' ');
    raw=raw.replace(/\{\{c\d+::([\s\S]*?)(?:::[^}]*)?\}\}/g,' ');
    raw=raw.replace(/\s+/g,' ').trim();
    if(raw.length>1000)raw=raw.slice(0,1000).trim();
    return raw;
  }

  function isExcludedNode(el){
    if(!el||el.nodeType!==1)return true;
    if(el.matches&&el.matches(EXCLUDE_SEL))return true;
    if(el.closest&&el.closest(EXCLUDE_SEL))return true;
    try{
      var st=window.getComputedStyle(el);
      if(st&&(st.display==='none'||st.visibility==='hidden'))return true;
    }catch(_){}
    return false;
  }

  function findTargets(){
    var root=document.body;
    if(!root)return [];
    var candidates=root.querySelectorAll(BLOCK_SEL);
    var targets=[];
    for(var i=0;i<candidates.length;i++){
      var el=candidates[i];
      if(isExcludedNode(el))continue;
      if(el.querySelector(BLOCK_SEL))continue;
      targets.push(el);
    }
    if(targets.length===0&&!isExcludedNode(root)){
      targets.push(root);
    }
    return targets;
  }

  function hasLiveNodes(anchor){
    var existingKey=anchor.getAttribute('data-mj-bound-token');
    if(existingKey!==TOKEN)return false;
    var sids=(anchor.getAttribute('data-mj-bound-sids')||'').split(',');
    if(!sids.length||!sids[0])return false;
    for(var i=0;i<sids.length;i++){
      var e=entries[sids[i]];
      if(!e||!document.body.contains(e.btn)||!document.body.contains(e.box))return false;
    }
    return true;
  }

  function makeButton(sid,label,text){
    var btn=document.createElement('button');
    btn.type='button';
    btn.className='memo-translate-btn';
    btn.setAttribute('data-mj-translate-owned','1');
    btn.setAttribute('data-mj-sid',sid);
    btn.textContent=label;
    btn.addEventListener('click',function(ev){
      ev.preventDefault();
      ev.stopPropagation();
      var entry=entries[sid];
      if(!entry)return;
      if(entry.box.getAttribute('data-mj-has-result')==='1'){
        var nowHidden=!entry.box.hidden;
        entry.box.hidden=nowHidden;
        entry.btn.setAttribute('data-state',nowHidden?'':'active');
        entry.btn.textContent=nowHidden?entry.defaultLabel:'\u6536\u8d77';
        return;
      }
      entry.btn.setAttribute('data-state','loading');
      entry.btn.textContent='\u2026';
      postBridge({type:'translateRequest',token:TOKEN,sid:sid,text:text});
    });
    return btn;
  }

  function makeBox(sid){
    var box=document.createElement('div');
    box.className='memo-translation';
    box.setAttribute('data-mj-translate-owned','1');
    box.setAttribute('data-mj-sid',sid);
    box.hidden=true;
    return box;
  }

  function scan(){
    if(!document.body)return;
    suppressObserver=true;
    try{
      var targets=findTargets();
      var newlyRegistered=[];
      for(var i=0;i<targets.length;i++){
        var el=targets[i];
        if(hasLiveNodes(el))continue;
        var clean=extractCleanText(el);
        if(!clean||!HAS_WORD.test(clean))continue;
        var sentences=segmentSentences(clean).filter(function(s){
          return s&&s.length<=1000&&HAS_WORD.test(s);
        });
        if(sentences.length===0)continue;
        var frag=document.createDocumentFragment();
        var sids=[];
        for(var j=0;j<sentences.length;j++){
          var sid='s'+(seq++);
          var sentence=sentences[j];
          var label=sentences.length>1?('\u8bd1'+(j+1)):'\u8bd1';
          var btn=makeButton(sid,label,sentence);
          var box=makeBox(sid);
          entries[sid]={btn:btn,box:box,text:sentence,defaultLabel:label};
          frag.appendChild(btn);
          frag.appendChild(box);
          sids.push(sid);
          newlyRegistered.push({sid:sid,text:sentence});
        }
        if(el===document.body||el.tagName==='TD'||el.tagName==='TH'||el.tagName==='LI'){
          el.appendChild(frag);
        }else if(el.parentNode){
          el.parentNode.insertBefore(frag,el.nextSibling);
        }
        el.setAttribute('data-mj-bound-token',TOKEN);
        el.setAttribute('data-mj-bound-sids',sids.join(','));
      }
      if(newlyRegistered.length>0){
        postBridge({type:'translateRegister',token:TOKEN,items:newlyRegistered});
      }
    }finally{
      suppressObserver=false;
    }
  }

  function apply(payload){
    if(!payload||payload.token!==TOKEN)return;
    var entry=entries[payload.sid];
    if(!entry)return;
    var btn=entry.btn;
    var box=entry.box;
    suppressObserver=true;
    try{
      var st=payload.status;
      if(st==='downloading'){
        box.removeAttribute('data-mj-has-result');
        box.textContent='\u6b63\u5728\u4e0b\u8f7d\u79bb\u7ebf\u6a21\u578b\u2026';
        box.hidden=false;
        btn.setAttribute('data-state','loading');
        btn.textContent='\u2026';
      }else if(st==='translated'){
        box.textContent=payload.translatedText||'';
        box.setAttribute('data-mj-has-result','1');
        box.hidden=false;
        btn.setAttribute('data-state','active');
        btn.textContent='\u6536\u8d77';
      }else if(st==='sameLanguage'){
        box.textContent='\u4e0e\u76ee\u6807\u8bed\u8a00\u76f8\u540c';
        box.setAttribute('data-mj-has-result','1');
        box.hidden=false;
        btn.setAttribute('data-state','active');
        btn.textContent='\u6536\u8d77';
      }else if(st==='chooseSource'){
        box.removeAttribute('data-mj-has-result');
        box.textContent='';
        var lbl=document.createElement('div');
        lbl.className='memo-translate-picker-label';
        lbl.textContent='\u65e0\u6cd5\u786e\u5b9a\u539f\u53e5\u8bed\u8a00\uff0c\u8bf7\u9009\u62e9\uff1a';
        box.appendChild(lbl);
        var list=Array.isArray(payload.candidates)?payload.candidates:[];
        for(var k=0;k<list.length;k++){
          (function(c){
            var choice=document.createElement('button');
            choice.type='button';
            choice.className='memo-translate-choice';
            choice.setAttribute('data-mj-translate-owned','1');
            choice.textContent=c.label||c.code;
            choice.addEventListener('click',function(ev){
              ev.preventDefault();
              ev.stopPropagation();
              btn.setAttribute('data-state','loading');
              btn.textContent='\u2026';
              postBridge({
                type:'translateRequest',
                token:TOKEN,
                sid:payload.sid,
                text:entry.text,
                sourceLang:c.code
              });
            });
            box.appendChild(choice);
          })(list[k]);
        }
        box.hidden=false;
        btn.setAttribute('data-state','');
        btn.textContent=entry.defaultLabel;
      }else if(st==='cancelled'){
        box.removeAttribute('data-mj-has-result');
        box.textContent='';
        box.hidden=true;
        btn.setAttribute('data-state','');
        btn.textContent=entry.defaultLabel;
      }else if(st==='error'){
        box.removeAttribute('data-mj-has-result');
        box.textContent=payload.message||'\u7ffb\u8bd1\u6682\u4e0d\u53ef\u7528';
        box.hidden=false;
        btn.setAttribute('data-state','');
        btn.textContent=entry.defaultLabel;
      }
    }finally{
      suppressObserver=false;
    }
  }

  function cleanup(){
    if(observer){observer.disconnect();observer=null;}
    if(scanTimer){clearTimeout(scanTimer);scanTimer=null;}
    var owned=document.querySelectorAll('[data-mj-translate-owned]');
    for(var i=0;i<owned.length;i++){
      if(owned[i].parentNode)owned[i].parentNode.removeChild(owned[i]);
    }
    var bound=document.querySelectorAll('[data-mj-bound-token]');
    for(var j=0;j<bound.length;j++){
      bound[j].removeAttribute('data-mj-bound-token');
      bound[j].removeAttribute('data-mj-bound-sids');
    }
    entries={};
  }

  if(typeof MutationObserver==='function'&&document.body){
    observer=new MutationObserver(function(mutations){
      if(suppressObserver)return;
      var relevant=false;
      for(var i=0;i<mutations.length;i++){
        var m=mutations[i];
        var t=m.target;
        if(t&&t.nodeType===1&&t.hasAttribute&&t.hasAttribute('data-mj-translate-owned'))continue;
        relevant=true;
        break;
      }
      if(!relevant)return;
      if(scanTimer)clearTimeout(scanTimer);
      scanTimer=setTimeout(scan,60);
    });
    observer.observe(document.body,{childList:true,subtree:true});
  }

  window.__mjTranslate={token:TOKEN,scan:scan,apply:apply,cleanup:cleanup};
  scan();
})();
'''
        .replaceAll('__MJ_TOKEN__', encodedToken)
        .replaceAll('__MJ_LOCALE__', encodedLocale);
  }

  /// Safely serializes a translation update payload to invoke `window.__mjTranslate.apply(...)`.
  static String applyTranslationPayloadScript(Map<String, Object?> payload) {
    return 'window.__mjTranslate&&window.__mjTranslate.apply(${jsonEncode(payload)});';
  }

  /// Cleans up all injected translation buttons, boxes, and observers.
  static String cleanupTranslationScript() {
    return 'window.__mjTranslate&&window.__mjTranslate.cleanup();';
  }
}
