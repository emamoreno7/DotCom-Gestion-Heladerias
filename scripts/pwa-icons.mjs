import sharp from 'sharp';
import {mkdir} from 'node:fs/promises';
const dir='public/brand',input=dir+'/che-gelato.webp';
await mkdir(dir,{recursive:true});
for(const [name,size] of [['pwa-192.png',192],['pwa-512.png',512],['apple-touch-icon.png',180]])await sharp(input).resize(size,size,{fit:'cover'}).flatten({background:'#123d2e'}).png().toFile(dir+'/'+name);
const safe=await sharp(input).resize(400,400,{fit:'cover'}).flatten({background:'#123d2e'}).png().toBuffer();
await sharp({create:{width:512,height:512,channels:3,background:'#0d3026'}}).composite([{input:safe,gravity:'centre'}]).png().toFile(dir+'/pwa-maskable-512.png');
console.log('Che Gelato! PWA icons generated');
