# Che Gelato! · ByDotCom

Primera aplicación operativa para una única heladería. Rama feat/pos-app. Next.js, Neon Auth y PostgreSQL.

## Arranque — pendiente de validación integral

1. Instalar dependencias con `npm install`, revisar y auditar el lockfile.
2. Configurar `.env.local` según `.env.example`. Nunca publicar secretos. DATABASE_URL debe ser una credencial dedicada con permiso de SET ROLE chegelato_reader, sin acceso de propietario; exigir TLS. APP_ORIGIN debe coincidir exactamente con el origen del navegador. NEON_AUTH_COOKIE_SECRET debe tener al menos 32 caracteres aleatorios.
3. Crear el usuario inicial mediante Neon Auth y verificar email. Un administrador debe asignar una única organización y sucursal activa, membresía owner, caja y catálogo/precios. No existe alta automática por registro.
4. Ejecutar `npm test`, `npm run build`, `npm run dev`. Validar login, venta, impresión y entrega en desarrollo antes de promover.

Las migraciones 001–007 están probadas en Neon development. La interfaz no simula ventas ni pagos. Pago electrónico es registro manual, no confirmación de pasarela. Impresión mediante diálogo del navegador, QR contiene identificador del ticket; no es comprobante fiscal. El MVP admite formatos de peso fijo con sabores en mostrador y productos por unidad. Peso variable y selección de sabores en caja pendientes de interfaz. Compras, inventario y producción aún sin pantallas.
