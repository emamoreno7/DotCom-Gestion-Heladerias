import './globals.css';
import InstallApp from './install-app';
export const metadata={title:'Che Gelato! · ByDotCom',description:'Gestión integral de heladería artesanal',manifest:'/manifest.webmanifest',icons:{icon:[{url:'/brand/pwa-192.png',type:'image/png',sizes:'192x192'},{url:'/brand/favicon.svg',type:'image/svg+xml'}],apple:[{url:'/brand/apple-touch-icon.png',sizes:'180x180',type:'image/png'}]},appleWebApp:{capable:true,title:'Che Gelato!',statusBarStyle:'default'},applicationName:'Che Gelato!'};
export const viewport={width:'device-width',initialScale:1,themeColor:'#123d2e'};
export default function RootLayout({children}){return <html lang="es"><body>{children}<InstallApp/></body></html>}
