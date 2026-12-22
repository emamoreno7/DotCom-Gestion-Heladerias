'use client';
import {useEffect,useRef,useState} from 'react';
import {ticketScanValue,stopCamera,frameSize} from '../lib/ticket-scan.mjs';
function friendly(e){
 if(e?.name==='NotAllowedError'||e?.name==='SecurityError')return 'No hay permiso para usar la cámara. Revisá los permisos del navegador.';
 if(e?.name==='NotFoundError')return 'No se encontró una cámara disponible.';
 if(e?.name==='NotReadableError')return 'La cámara está ocupada o no se pudo iniciar.';
 return 'No se pudo iniciar el lector. Podés usar una imagen o ingresar el número del pedido.';
}
export default function TicketScanner({onCode,onClose}){
 const video=useRef(null),streamRef=useRef(null),fileRef=useRef(null),callback=useRef(onCode),closed=useRef(false),generation=useRef(0),timer=useRef(null),decoder=useRef(null),found=useRef(false);
 const [status,setStatus]=useState('Preparando lector…'),[error,setError]=useState(''),[camera,setCamera]=useState(false),[working,setWorking]=useState(false);
 callback.current=onCode;
 function stop(){generation.current++;clearTimeout(timer.current);timer.current=null;stopCamera(streamRef.current);streamRef.current=null;if(video.current)video.current.srcObject=null}
 function accept(raw){const token=ticketScanValue(raw);if(!token){setStatus('El QR no corresponde a un ticket de Che Gelato.');return false}if(found.current||closed.current)return true;found.current=true;stop();callback.current(token);return true}
 async function getDecoder(){if(!decoder.current){const mod=await import('jsqr');decoder.current=mod.default;if(typeof decoder.current!=='function')throw Error('Decoder unavailable')}return decoder.current}
 async function start(){
  stop();const run=generation.current;setError('');setCamera(false);setWorking(true);setStatus('Solicitando acceso a la cámara…');
  try{
   if(!navigator.mediaDevices?.getUserMedia)throw Error('Camera unavailable');
   const decode=await getDecoder();if(closed.current||run!==generation.current)return;
   const stream=await navigator.mediaDevices.getUserMedia({audio:false,video:{facingMode:{ideal:'environment'},width:{ideal:1280},height:{ideal:720}}});
   if(closed.current||run!==generation.current){stopCamera(stream);return}
   streamRef.current=stream;const element=video.current;if(!element){stopCamera(stream);return}
   element.srcObject=stream;await element.play();
   if(closed.current||run!==generation.current)return;
   setCamera(true);setWorking(false);setStatus('Acercá el QR al recuadro.');
   const canvas=document.createElement('canvas'),ctx=canvas.getContext('2d',{willReadFrequently:true});
   if(!ctx)throw Error('Canvas unavailable');
   const tick=()=>{if(closed.current||run!==generation.current||found.current)return;
    try{const dimensions=frameSize(element.videoWidth,element.videoHeight);
     if(element.readyState>=2&&dimensions){const {width,height}=dimensions;if(canvas.width!==width||canvas.height!==height){canvas.width=width;canvas.height=height}ctx.drawImage(element,0,0,width,height);const pixels=ctx.getImageData(0,0,width,height);const result=decode(pixels.data,width,height,{inversionAttempts:'dontInvert'});if(result&&accept(result.data))return}
    }catch{stop();setCamera(false);setError('No se pudo leer la cámara. Reintentá o elegí una imagen.');return}
    timer.current=setTimeout(tick,160);
   };tick();
  }catch(e){if(closed.current||run!==generation.current)return;stop();setCamera(false);setWorking(false);setError(friendly(e));setStatus('Usá una alternativa de lectura.')}
 }
 useEffect(()=>{closed.current=false;found.current=false;start();return()=>{closed.current=true;stop()}},[]);
 async function readImage(file){
  if(!file||found.current)return;stop();const run=generation.current;setCamera(false);setWorking(true);setError('');setStatus('Leyendo imagen…');
  let url;
  try{
   if(!file.type.startsWith('image/')||file.size>15*1024*1024)throw Error('Elegí una imagen de hasta 15 MB.');
   const decode=await getDecoder();if(closed.current||run!==generation.current)return;
   url=URL.createObjectURL(file);const img=new Image();img.src=url;await img.decode();
   if(closed.current||run!==generation.current)return;
   const dimensions=frameSize(img.naturalWidth,img.naturalHeight,1800);if(!dimensions)throw Error('Imagen inválida.');
   const canvas=document.createElement('canvas');canvas.width=dimensions.width;canvas.height=dimensions.height;
   const ctx=canvas.getContext('2d',{willReadFrequently:true});if(!ctx)throw Error('No se pudo leer la imagen.');
   ctx.drawImage(img,0,0,canvas.width,canvas.height);const pixels=ctx.getImageData(0,0,canvas.width,canvas.height);
   const result=decode(pixels.data,canvas.width,canvas.height,{inversionAttempts:'attemptBoth'});
   if(!result||!accept(result.data))throw Error('No se encontró un QR válido de Che Gelato. Probá con una captura más cercana y nítida.');
  }catch(e){if(!closed.current&&run===generation.current){setError(e.message||'No se pudo leer la imagen.');setStatus('Elegí otra imagen o ingresá el número del pedido.')}}
  finally{if(url)URL.revokeObjectURL(url);if(!closed.current&&run===generation.current)setWorking(false);if(fileRef.current)fileRef.current.value=''}
 }
 useEffect(()=>{const handler=e=>{if(e.key==='Escape')onClose()};document.addEventListener('keydown',handler);return()=>document.removeEventListener('keydown',handler)},[onClose]);
 useEffect(()=>{const handler=()=>{if(document.hidden){stop();setCamera(false);setWorking(false);setStatus('Cámara pausada. Reanudá cuando quieras.')}};document.addEventListener('visibilitychange',handler);return()=>document.removeEventListener('visibilitychange',handler)},[]);
 return <div className="scanner-overlay" role="dialog" aria-modal="true" aria-label="Escanear QR de pedido"><section className="scanner-panel"><div className="section-head"><h2>Escanear ticket</h2><button autoFocus onClick={onClose}>Cerrar</button></div><div className={'scanner-preview '+(camera?'live':'')}><video ref={video} playsInline muted autoPlay aria-label="Vista de cámara"/>{camera&&<div className="scanner-target" aria-hidden="true"/>}{!camera&&<span>QR</span>}</div><p role="status">{status}</p>{error&&<p className="error" role="alert">{error}</p>}<div className="scanner-actions"><button className="primary" disabled={working||camera} onClick={start}>{working?'Procesando…':'Activar cámara'}</button><button onClick={()=>fileRef.current?.click()}>Leer imagen del QR</button><input ref={fileRef} type="file" accept="image/*" hidden onChange={e=>readImage(e.target.files?.[0])}/><button onClick={onClose}>Ingresar número</button></div><small>La imagen se procesa en este dispositivo. Solo se consulta el identificador del pedido; no se envía la foto ni se confirma la entrega.</small></section></div>
}
