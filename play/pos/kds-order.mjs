// Unknown timestamps go last. Equal timestamps retain their input order.
function timestamp(value){const n=Date.parse(value);return Number.isFinite(n)?n:Infinity;}
export function compareKdsTimes(a,b){const x=timestamp(a),y=timestamp(b);return x===y?0:x<y?-1:1;}
export function sortKdsBoard(board){
 if(!board)return;
 const cards=[...board.querySelectorAll('.kds-production-card[data-kds-start]')];
 cards.sort((a,b)=>compareKdsTimes(a.dataset.kdsStart,b.dataset.kdsStart));
 cards.forEach((card,index)=>{card.style.order=String(index);});
}
