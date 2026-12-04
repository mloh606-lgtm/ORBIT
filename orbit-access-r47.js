/* R4.7: skip navigation, dialog keyboard containment and focus restoration. */
(()=>{'use strict';
const visible=e=>!!e&&e.isConnected&&e.getClientRects().length>0&&getComputedStyle(e).visibility!=='hidden';
const focusables=e=>Array.from(e.querySelectorAll('a[href],button,input,select,textarea,summary,[tabindex]')).filter(x=>!x.disabled&&x.tabIndex>=0&&visible(x)&&!x.closest('[inert]'));
let active=null,returnTo=null,lastOutside=null;
function dialog(){const all=Array.from(document.querySelectorAll('[role="dialog"][aria-modal="true"]')).filter(visible);return all[all.length-1]||null}
document.addEventListener('focusin',e=>{if(!dialog())lastOutside=e.target});
function sync(){const next=dialog();if(next===active){if(next&&!next.contains(document.activeElement)){const target=focusables(next)[0]||next;if(target===next)next.tabIndex=-1;target.focus({preventScroll:true})}return;}const old=active;active=next;if(next){if(!old)returnTo=lastOutside||document.activeElement;if(!next.contains(document.activeElement)){const target=focusables(next)[0]||next;if(target===next)next.tabIndex=-1;target.focus({preventScroll:true})}}else if(old){if(visible(returnTo))returnTo.focus({preventScroll:true});returnTo=null}}
document.addEventListener('keydown',e=>{if(e.key!=='Tab')return;const d=dialog();if(!d)return;const f=focusables(d);if(!f.length){e.preventDefault();d.tabIndex=-1;d.focus();return}const i=f.indexOf(document.activeElement);if(i<0||(e.shiftKey&&i===0)||(!e.shiftKey&&i===f.length-1)){e.preventDefault();f[e.shiftKey?f.length-1:0].focus()}});
new MutationObserver(sync).observe(document.body,{subtree:true,childList:true,attributes:true,attributeFilter:['class','hidden','style','aria-hidden']});sync();
})();