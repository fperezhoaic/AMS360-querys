EXEC ('TRUNCATE TABLE INDICADORES.DIRECT_BILL_AMS') AT [PTRCAL];
-- Ajuste al Query. Version 1.2

INSERT INTO OPENQUERY([PTRCAL], ' SELECT CODDIVADMIN, DESCDIVADMIN, CODDPTOADMIN, DESCDPTOADMIN, 
CODASEGURADORA, DESCASEGURADORA, STSPOLIZA, DESCTOB, DESCTPOPOLIZA, 
LOBPOLIZA, NROFACTURA, NROPOLIZA, CODBROKER, NBREBROKER, PORCCOMMBROKER, 
MTOCOMMBROKER, MTOCOMMPAGBROKER, MTOCOMMPENDBROKER, STSPAGOBROKER, 
VIGENCIADESDE, VIGENCIAHASTA, FECHAEFECTIVA, CODCLIENTE, 
NOMCLIENTE, METODOCOBRO, MTOFACTURA, FECHAPAGO, COMMRECIBIDASTMT, 
COMMRECIBIDAACUM, METODOPAGOSTMT, CONCILIACION, EDOPAGOASEGURADORA 
FROM INDICADORES.DIRECT_BILL_AMS WHERE 1=0 ')

SELECT
    -- 1. Estructura Administrativa
    gldiv.ShortName AS CodDivAdministrativa,
    ISNULL(gldiv.Name, bpi.GLDivCode) AS Div_Administrativa,
    gldept.ShortName AS CodDepAdministrativo,
    ISNULL(gldept.Name, bpi.GLDeptCode) AS Dep_Administrativo,

    -- 2. Aseguradora y Póliza
    ISNULL(comp.ShortName, bpi.CoCode) AS Cod_Aseguradora,
    comp.Name AS Nom_Aseguradora,
    ISNULL(ps.Description, bpi.RenewalRptFlag) AS Desc_Estatus_Poliza,
    ISNULL(tob.Description, bpi.TypeOfBus) AS Desc_TOB,
    ISNULL(pt.Description, bpi.PolType) AS Desc_Tipo_Poliza,
    bpi.PolTypeLOB AS Lob_Poliza,
    inv.InvNo AS Num_Factura,
    bpi.PolNo AS Num_Poliza,

    -- 3. Datos del Broker
    brk.ShortName AS CodBroker,
    LTRIM(RTRIM(
        ISNULL(brk.FirstName, '') +
        CASE WHEN brk.Midname IS NOT NULL AND brk.Midname <> '' THEN ' ' + brk.Midname ELSE '' END +
        CASE WHEN brk.LastName IS NOT NULL AND brk.LastName <> '' THEN ' ' + brk.LastName ELSE '' END
    )) AS Nom_Broker,

    -- 4. Comisiones del Broker y Estado de Pago
    ISNULL(comm.Percentage, 0) AS Porcentaje_Comision_Broker,
    ISNULL(comm.CommAmt, 0) AS Monto_Comision_Broker,
    ISNULL(com_bro.CommPagado, 0) AS Monto_Comision_Pagada_Broker,
    ISNULL(com_bro.CommPendiente, 0) AS Monto_Comision_Pendiente_Broker,

    -- Estado Determinístico del Pago al Broker basado en el balance del Statement
    CASE
        WHEN ISNULL(com_bro.CantCommStmt, 0) = 0 THEN 'SIN STATEMENT DE PAGO'
        WHEN ISNULL(com_bro.CommPendiente, 0) <= 0 THEN 'PAGADA AL BROKER'
        ELSE 'PENDIENTE DE PAGO AL BROKER'
    END AS Estado_Pago_Broker,

    -- 5. Cronología de Fechas
    CONVERT(VARCHAR(10), bpi.PolEffDate, 111) AS Fec_Ini_Vig_Poliza,
    CONVERT(VARCHAR(10), bpi.PolExpDate, 111) AS Fec_Fin_Poliza,
    CONVERT(VARCHAR(10), bpi.PolEffDate, 111) AS Fec_Efec_Poliza,

    -- 6. Datos del Cliente
    cust.CustNo AS Cod_Cliente,
    COALESCE(
        NULLIF(LTRIM(RTRIM(cust.FirmNameCust)), ''),
        LTRIM(RTRIM(ISNULL(cust.FirstName, '') + ' ' + ISNULL(cust.LastName, '')))
    ) AS Nom_Cliente,
    inv_attr.BillMethod AS Metodo_Cobro,
    CAST(ISNULL(inv_attr.Monto_Total_IT, 0) AS DECIMAL(18,2)) AS Monto_Factura,

    -- 7. Información del Pago de la Aseguradora
    CONVERT(VARCHAR(10), dbsd.ChangedDate, 111) AS Fecha_Pago_Registrado,
    CAST(ISNULL(dbsd.Type2CommRecvStmt, 0) AS DECIMAL(18,2)) AS Comision_Recibida_Stmt,
    CAST(ISNULL(dbsd.Type2CommRecvToDate, 0) AS DECIMAL(18,2)) AS Comision_Recibida_Acumulada,
    dbsd.Type2Method AS Metodo_Pago_Stmt,
    dbsd.Type2ReconComplete AS Conciliacion_Completada,

    CASE
        WHEN dbsd.InvId IS NOT NULL AND ISNULL(dbsd.Type2CommRecvStmt, 0) > 0 THEN 'PAGADA POR ASEGURADORA'
        ELSE 'PENDIENTE DE PAGO'
    END AS Estado_Pago_Aseguradora

FROM dbo.AFW_Invoice inv
LEFT JOIN (
    SELECT
        it_sub.InvId,
        MAX(it_sub.BillMethod) AS BillMethod,
        SUM(it_sub.GrossAmt) AS Monto_Total_IT
    FROM dbo.AFW_InvoiceTransaction it_sub
    GROUP BY it_sub.InvId
) AS inv_attr
    ON inv_attr.InvId = inv.InvId
LEFT JOIN dbo.AFW_DirectBillStmtDetail dbsd
    ON dbsd.InvId = inv.InvId
LEFT JOIN (
    SELECT
        *,
        ROW_NUMBER() OVER (PARTITION BY PolId ORDER BY PolEffDate DESC) AS rn
    FROM dbo.AFW_BasicPolInfo
) bpi
    ON inv.PolId = bpi.PolId
   AND bpi.rn = 1
LEFT JOIN dbo.AFW_Broker brk
    ON bpi.BrokerCode = brk.BrokerCode
JOIN dbo.AFW_InvoiceCommission comm
    ON inv.InvId = comm.InvId
   AND comm.CommPersType = 'B'
OUTER APPLY (
    SELECT
        SUM(ISNULL(psd.AmtPaidStmt, 0)) AS CommPagado,
        SUM(ISNULL(psd.PayableBal, 0)) AS CommPendiente,
        COUNT(DISTINCT psd.PSHId) AS CantCommStmt
    FROM dbo.AFW_PayStatementDetail psd
    INNER JOIN dbo.AFW_PayStatementHeader psh
        ON psh.PSHId = psd.PSHId
    WHERE psh.StmtForType = 'B'
      AND psd.InvId = inv.InvId
) AS com_bro
LEFT JOIN dbo.AFW_GeneralLedgerDivision gldiv
    ON bpi.GLDivCode = gldiv.GLDivCode
LEFT JOIN dbo.AFW_GeneralLedgerDepartment gldept
    ON bpi.GLDeptCode = gldept.GLDeptCode
LEFT JOIN dbo.AFW_Company comp
    ON bpi.CoCode = comp.CoCode
LEFT JOIN dbo.AFW_Customer cust
    ON bpi.CustId = cust.CustId
LEFT JOIN dbo.AFW_PrCode ps
    ON CAST(bpi.RenewalRptFlag AS VARCHAR(50)) = CAST(ps.Code AS VARCHAR(50))
   AND ps.AttrCode = 'SST'
LEFT JOIN dbo.AFW_PrCode tob
    ON CAST(bpi.TypeOfBus AS VARCHAR(50)) = CAST(tob.Code AS VARCHAR(50))
   AND tob.AttrCode = 'TB'
LEFT JOIN dbo.AFW_PrCode pt
    ON CAST(bpi.PolType AS VARCHAR(50)) = CAST(pt.Code AS VARCHAR(50))
   AND pt.AttrCode = 'TP'
WHERE inv_attr.BillMethod = 'P'
  AND bpi.BillMethod = 'P'
  AND inv_attr.Monto_Total_IT <> 0;