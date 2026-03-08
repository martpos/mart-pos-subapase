-- Canonical fiscal seed fragment for minimum Factus reference data.

insert into public.fe_reference_codes (category, code, name) values
('invoice_document_code', '01', 'Factura electronica de venta'),
('invoice_document_code', '03', 'Instrumento electronico de transmision - tipo 03'),
('invoice_operation_type', '10', 'Estandar'),
('invoice_operation_type', '11', 'Mandatos'),
('invoice_operation_type', '12', 'Transporte'),
('credit_note_correction_concept', '1', 'Devolucion parcial de los bienes y/o no aceptacion parcial del servicio'),
('credit_note_correction_concept', '2', 'Anulacion de factura electronica'),
('credit_note_correction_concept', '3', 'Rebaja o descuento parcial o total'),
('credit_note_correction_concept', '4', 'Ajuste de precio'),
('credit_note_correction_concept', '5', 'Descuento comercial por pronto pago'),
('credit_note_correction_concept', '6', 'Descuento comercial por volumen de ventas'),
('credit_note_customization_id', '20', 'Nota Credito que referencia una factura electronica'),
('credit_note_customization_id', '22', 'Nota Credito sin referencia a una factura electronica'),
('product_standard_code', '1', 'Estandar de adopcion del contribuyente'),
('product_standard_code', '2', 'UNSPSC'),
('product_standard_code', '3', 'Partida Arancelaria'),
('product_standard_code', '4', 'GTIN'),
('identification_document_type', '3', 'Cedula de ciudadania'),
('identification_document_type', '6', 'NIT'),
('organization_type', '1', 'Persona Juridica'),
('organization_type', '2', 'Persona Natural'),
('payment_form', '1', 'Contado'),
('payment_form', '2', 'Credito')
on conflict do nothing;

insert into public.fe_tributes (id, code, name) values
(18, '01', 'IVA'),
(21, 'ZZ', 'No aplica')
on conflict do nothing;
