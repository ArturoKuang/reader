/** The look of help on the page. The book is serif, the tutor has a red edge, the reader's own words are yellow. */
export const helpStyles = `
:host{all:initial;position:absolute;left:0;top:0;width:100%;height:0;z-index:40;pointer-events:none;color-scheme:light;
  --ink:#23221f;--mut:#6b6a66;--line:#e4e3df;--soft:#f6f6f4;--panel:#fff;--hover:rgba(55,53,47,.07);--btn:#23221f;--btnink:#fff;
  --you:#fff2bd;--youline:#efc441;--youink:#40360f;--youmut:#6b5e20;--tutor:#c93d28;--lit:rgba(201,61,40,.16);--sel:rgba(35,120,226,.2);--selsoft:rgba(35,120,226,.09);--accent:#2378e2;
  --lift:0 0 0 1px rgba(30,28,24,.07),0 3px 8px rgba(30,28,24,.08),0 12px 32px rgba(30,28,24,.15);--ease:cubic-bezier(.2,.8,.2,1);
  --serif:'Iowan Old Style','Palatino Linotype',Palatino,Georgia,serif}
:host([data-dark]){color-scheme:dark;--ink:#e9e7e2;--mut:#aaa7a0;--line:#3a3936;--soft:#232322;--panel:#2a2a28;--hover:rgba(255,255,255,.09);--btn:#e9e7e2;--btnink:#191918;
  --you:#3d3516;--youline:#cfa836;--youink:#f6eabb;--youmut:#cfc08a;--tutor:#ff7c65;--lit:rgba(255,124,101,.24);--sel:rgba(84,152,240,.36);--selsoft:rgba(84,152,240,.16);--accent:#5b9ff0;
  --lift:0 0 0 1px rgba(255,255,255,.1),0 12px 32px rgba(0,0,0,.5)}
:host([data-android]){--you:#ffeeb0}:host([data-android][data-dark]){--you:#403714}
*{box-sizing:border-box;margin:0;-webkit-tap-highlight-color:transparent}
.ui{pointer-events:auto;font:15px/1.5 -apple-system,BlinkMacSystemFont,Roboto,system-ui,sans-serif;color:var(--ink);-webkit-font-smoothing:antialiased;-webkit-text-size-adjust:none;overflow-wrap:anywhere;-webkit-user-select:none;user-select:none}
button,input,textarea{font:inherit;color:inherit;border-radius:0;-webkit-appearance:none;appearance:none}
:host(:not([data-android])) [data-script]{font-family:sans-serif}
input,textarea{user-select:text;-webkit-user-select:text}
button{background:none;border:0;padding:0;text-align:left;cursor:pointer}
:focus-visible{outline:2px solid var(--accent);outline-offset:2px;border-radius:8px}
svg{display:block}
.box{position:absolute;border-radius:2px}
.box.sel{background:var(--sel)}.soft .box.sel{background:var(--selsoft)}.box.lit{background:var(--lit)}
.fresh{background:rgba(239,196,65,.5);animation:fresh 1.8s var(--ease) forwards}@keyframes fresh{30%{opacity:1}to{opacity:0}}

.bub{position:absolute;width:max-content;max-width:min(350px,calc(100% - 16px));background:var(--panel);border-radius:22px;box-shadow:var(--lift);padding:7px;animation:rise .2s var(--ease)}
:host([data-android]) .bub{border-radius:20px}
@keyframes rise{from{opacity:0;transform:translateY(5px) scale(.98)}}
.actions{display:flex;align-items:center;flex-wrap:wrap;gap:4px 5px}
.card .actions{margin-top:11px}.card>.in>.actions:first-child{margin-top:0;padding-right:34px}
.primary,.quiet{min-height:44px;display:inline-flex;align-items:center;border-radius:99px;white-space:nowrap}
.primary{background:var(--btn);color:var(--btnink);padding:6px 17px;font-weight:600;transition:transform .1s}.primary:active{transform:scale(.97)}
.quiet{padding:6px 11px;color:var(--mut)}.quiet:active,.quiet[aria-expanded=true]{background:var(--hover);color:var(--ink)}
button:disabled{opacity:.45;cursor:default}
.more{margin-left:auto;min-width:44px;justify-content:center}
.bub .primary{padding-inline:12px}
.bub [data-act=write]{min-width:44px;justify-content:center;padding-inline:8px;color:var(--ink)}
.mine{display:block;width:100%;background:var(--you);color:var(--youink);border-radius:15px 15px 9px 9px;padding:9px 13px;margin-bottom:7px}
.mine small{display:block;color:var(--youmut);font-size:12.5px;margin-top:2px}.mine span{display:-webkit-box;-webkit-line-clamp:4;-webkit-box-orient:vertical;overflow:hidden}
.bub .mine small,.bub.tight .mine span{overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.bub.brief .mine span{-webkit-line-clamp:1}
.bub.tight{display:flex;align-items:center;gap:6px;max-width:min(540px,calc(100% - 16px))}
.bub.tight .mine{flex:1;min-width:44px;margin:0;padding:4px 10px;line-height:19px;border-radius:14px}
.bub.tight .mine span{display:block}
.bub.tight .mine small{line-height:16px;margin-top:1px}
.bub.tight .actions{flex-shrink:0}
@media(max-width:359px){.bub.tight .actions{gap:0}.bub.tight .primary{padding-inline:8px}.bub.tight [data-act=write]{padding-inline:4px}}
.mine.word{background:var(--panel);box-shadow:inset 0 0 0 1.5px var(--youline);color:var(--ink)}.mine.word small{color:var(--mut)}
.card .mine{border-radius:12px;margin:0 0 8px}

.card{position:absolute;overflow:hidden}.card>.in{position:relative;padding:14px 18px 11px;border-radius:18px;background:var(--soft)}
.card.lifted{overflow:visible}.card.lifted>.in{background:var(--panel);box-shadow:var(--lift)}
.card.beside{border-radius:22px;background:var(--panel);box-shadow:var(--lift);animation:aside .3s var(--ease)}.card.beside>.in{padding:16px 17px 12px;border-radius:0;background:none}
.card.beside .actions{gap:4px 0}.card.beside.tutor>.in::before{content:none}
@keyframes aside{from{opacity:0;transform:translateX(14px)}}
.wire{position:absolute;left:0;top:0;width:1px;height:1px;overflow:visible}.wire path{fill:none;stroke:var(--tutor);stroke-width:1.5;stroke-linecap:round;stroke-dasharray:1;animation:draw .3s var(--ease)}.wire.you path{stroke:var(--youline);stroke-width:2}
@keyframes draw{from{stroke-dashoffset:1}}
:host([data-paper]) .card:not(.lifted,.beside)>.in{background:none;padding-top:10px;padding-bottom:8px}
.card.tutor>.in::before{content:"";position:absolute;left:0;top:15px;bottom:16px;width:3px;border-radius:0 2px 2px 0;background:var(--tutor)}
.strip>.in,:host([data-paper]) .strip:not(.lifted)>.in{padding:0 4px;background:none}
.shut{position:absolute;z-index:2;right:4px;top:4px;width:44px;height:44px;display:grid;place-items:center;border-radius:50%;color:var(--mut)}.shut:active{background:var(--hover)}
.in>:first-child:not(.write,.yours,.actions){padding-right:30px}.in:has(>.write:first-child)>.shut{display:none}.in>.yours:first-child{padding-right:44px}.in:has(>.yours:first-child)>.shut{right:15px;top:11px;color:var(--youmut)}

.think{display:flex;align-items:center;gap:12px;color:var(--mut);min-height:46px}
.ribbon{flex:none;width:26px;height:36px;overflow:visible;position:relative;top:-14px;animation:sway 1.3s ease-in-out infinite;transform-origin:50% 0}
.ribbon path{fill:var(--tutor)}.ribbon .eyes{fill:#fff}.ribbon .pupils{fill:#23221f;animation:scan 1s steps(5) infinite}
.turn .ribbon{width:16px;height:22px;top:0}.turn .think{min-height:30px;font-size:14px}
@keyframes sway{0%,100%{transform:rotate(-5deg)}50%{transform:rotate(5deg)}}@keyframes scan{from{transform:translateX(-1.5px)}to{transform:translateX(1.7px)}}
.piece,.gloss,.turn,.check,.steps{animation:in .38s var(--ease) both}@keyframes in{from{opacity:0;transform:translateY(6px)}}
.gloss b{font-weight:650}.gloss p+p{margin-top:5px}.gloss .dim{color:var(--mut)}
.gloss .say{display:inline-flex;align-items:center;gap:6px;min-height:34px;color:var(--mut);font-size:14px}
.piece{display:block;width:calc(100% + 16px);margin:0 -8px 4px;padding:4px 8px;border-radius:8px}.piece:active{background:var(--hover)}
.piece q{display:block;font:italic 14px/1.45 var(--serif);color:var(--mut);quotes:none}
.step{display:flex;gap:10px;width:calc(100% + 16px);margin:0 -8px;padding:7px 8px;border-radius:10px}.step:active{background:var(--hover)}
.strip .step{width:100%;margin:0;background:var(--soft)}:host([data-paper]) .strip .step{background:none;padding-block:3px}
.step i{flex:none;width:18px;height:18px;margin-top:2px;border-radius:50%;background:var(--tutor);color:var(--panel);font:600 11px/18px -apple-system,Roboto,sans-serif;text-align:center}
.turn{margin-top:10px;padding-top:10px;border-top:1px solid var(--line);white-space:pre-line}.turn .asked{font-weight:600;margin-bottom:2px}
.beyond{display:inline-block;margin-top:6px;font-size:12.5px;color:var(--mut);border:1px dashed var(--mut);border-radius:5px;padding:0 6px}
.source{display:block;min-height:36px;color:var(--tutor);font-size:14px;text-decoration:underline;text-underline-offset:3px;text-decoration-thickness:1px}
.turn q{display:block;margin-top:6px;font:italic 15px/1.45 var(--serif);color:var(--mut);quotes:none}
.notice{color:var(--mut)}
.ask{display:flex;align-items:center;gap:6px;margin-top:11px;background:var(--panel);border-radius:24px;box-shadow:inset 0 0 0 1px var(--line);padding:4px 4px 4px 16px}
.ask:focus-within{box-shadow:inset 0 0 0 1.5px var(--ink)}.ask input{flex:1;min-width:0;border:0;background:none;outline:0;padding:6px 0;font-size:16px}
.ask button{flex:none;width:40px;height:40px;border-radius:50%;background:var(--btn);color:var(--btnink);display:grid;place-items:center}
.write{background:var(--you);color:var(--youink);border-radius:13px;padding:10px 14px 12px}.write:focus-within{box-shadow:0 0 0 2px var(--youline)}
.write input,.write textarea{display:block;width:100%;background:none;border:0;outline:0;padding:0;resize:none;font-size:16px;line-height:1.45}
.write input{color:var(--youmut);min-height:32px}.write textarea{min-height:74px;max-height:40vh}.write ::placeholder{color:var(--youmut);opacity:.9}
.check{margin-top:12px}.check b{display:block;font-weight:600;font-size:13.5px}.check .piece{position:relative;padding-left:24px;margin-bottom:0}.check .piece::before{content:"";position:absolute;left:9px;top:1em;width:5px;height:5px;border-radius:50%;background:var(--tutor)}
.yours{background:var(--you);color:var(--youink);border-radius:13px;padding:11px 14px;white-space:pre-line;user-select:text;-webkit-user-select:text}.yours .q{color:var(--youmut);font-size:14px;margin-bottom:3px}
.yours.word{background:var(--panel);box-shadow:inset 0 0 0 1.5px var(--youline);color:var(--ink)}.card .yours+.mine{margin-top:8px}

.num{position:absolute;width:17px;height:17px;border-radius:50%;background:var(--tutor);color:#fff;font:600 10.5px/17px -apple-system,Roboto,sans-serif;text-align:center;animation:pop .35s var(--ease) both}
:host([data-dark]) .num{color:#191918}.num::after{content:"";position:absolute;inset:-13px}.num[aria-expanded=false]{background:var(--panel);color:var(--tutor);box-shadow:inset 0 0 0 1.5px var(--tutor)}
@keyframes pop{from{opacity:0;transform:scale(.3)}}
.tick{position:absolute;width:2px;border-radius:1px;background:var(--tutor)}
.fin{position:fixed;left:50%;bottom:calc(var(--room-bottom, 0px) + 18px);transform:translateX(-50%);display:flex;align-items:center;gap:7px;height:46px;padding:0 20px 0 14px;border-radius:99px;font-weight:600;background:var(--panel);box-shadow:var(--lift);animation:fade .2s}
@keyframes fade{from{opacity:0}}[hidden]{display:none!important}

.clip{position:fixed;left:0;top:0;width:1px;height:1px;opacity:0}
.menu{position:absolute;z-index:3;min-width:216px;max-width:300px;overflow:auto;overscroll-behavior:contain;background:var(--panel);border-radius:22px;box-shadow:var(--lift);padding:8px;animation:rise .16s var(--ease)}
:host([data-android]) .menu{border-radius:16px}
.menu .row{display:flex;align-items:center;width:100%;min-height:44px;padding:8px 13px;border-radius:14px}.menu .row:active{background:var(--hover)}
.dots{display:flex;padding:2px 2px 6px;border-bottom:1px solid var(--line);margin-bottom:5px}
.dots button{width:44px;height:44px;display:grid;place-items:center;border-radius:12px}.dots i{width:24px;height:24px;border-radius:50%}.dots [aria-pressed=true] i{box-shadow:0 0 0 2px var(--panel),0 0 0 4px var(--ink)}

.hnd{position:absolute;width:2px;background:var(--accent);touch-action:none}.hnd::before{content:"";position:absolute;left:-4.5px;width:11px;height:11px;border-radius:50%;background:var(--accent)}.hnd::after{content:"";position:absolute;inset:-16px -18px}
.hnd.a::before{top:-10px}.hnd.z::before{bottom:-10px}
:host([data-android]) .hnd{width:0}:host([data-android]) .hnd::before{width:21px;height:21px;top:auto;bottom:-21px;left:0;border-radius:0 50% 50% 50%}
:host([data-android]) .hnd.a::before{left:-21px;border-radius:50% 0 50% 50%}:host([data-android]) .hnd::after{inset:0 -22px -30px}
:host([data-android]) .hnd.a.above::before{top:-21px;bottom:auto;border-radius:50% 50% 0 50%}
:host([data-android]) .hnd.a.above::after{inset:-30px -22px 0}
:host([data-android]) .hnd.rtl{transform:scaleX(-1)}
.busy .hnd{visibility:hidden}
@media (prefers-reduced-motion:reduce){*,*::before,*::after{animation-duration:.01ms!important;animation-delay:0s!important}}
`;
