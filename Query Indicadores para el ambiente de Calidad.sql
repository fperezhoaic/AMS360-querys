-- Ejecuta la limpieza en Oracle desde SQL Server
EXEC ('TRUNCATE TABLE INDICADORES.INDICADORES_SINGULAR_AMS') AT [PTRCAL];
 
 INSERT INTO OPENQUERY([PTRCAL], '
    SELECT ID,
        DIV_ADMINISTRATIVA, DEP_ADMINISTRATIVO, COD_ASEGURADORA,
        NOM_ASEGURADORA, NUM_POLIZA, DESC_ESTATUS_POLIZA,
        DESC_BILL_METHOD, DESC_TOB, DESC_TIPO_POLIZA,
        LOB_POLIZA, COD_BROKER_SHORT, NOM_BROKER,
        FEC_INI_VIG_POLIZA, FEC_FIN_POLIZA, FEC_EFEC_POLIZA,
        FEC_EFEC_FACTURA, FEC_REG_FACTURA, NUM_FACTURA,
        COD_LOB_FACTURA, DESC_LOB_FACTURA,
        COD_TIPO_TRAN, DESC_TIPO_TRAN, ESTADO_FACTURA,
        COD_CLIENTE, NOM_CLIENTE, ZIP_CODE, MONTO_FACTURA, BALANCE_FACTURA,
        CODDIVISION,CODDEPARTAMENTO,CIUDAD, CODBILLMETHOD,MTOCOMMORIG,MTOCOMMPAG,CANTCOMMSTMT,
        MTOCOMMPEND
        
    FROM INDICADORES.INDICADORES_SINGULAR_AMS 
    WHERE 1=0')
 SELECT 
    NULL,
    -- 1. Estructura Administrativa
    ISNULL(gldiv.Name, bpi.GLDivCode) AS Div_Administrativa,
    ISNULL(gldept.Name, bpi.GLDeptCode) AS Dep_Administrativo,

    -- 2. Aseguradora y P liza
    ISNULL(comp.ShortName, bpi.CoCode) AS Cod_Aseguradora,
    comp.Name AS Nom_Aseguradora,
    bpi.PolNo AS Num_Poliza,
    ISNULL(ps.Description, bpi.RenewalRptFlag) AS Desc_Estatus_Poliza,
    ISNULL(bm.Description, bpi.BillMethod) AS Desc_Bill_Method,
    ISNULL(tob.Description, bpi.TypeOfBus) AS Desc_TOB,
    ISNULL(pt.Description, bpi.PolType) AS Desc_Tipo_Poliza,
    bpi.PolTypeLOB AS Lob_Poliza,
    
    -- 3. Datos del Broker
    ISNULL(brk.ShortName,'99') AS Cod_Broker_Short,
    CASE 
        WHEN brk.BrokerCode IS NULL THEN 'DIRECTO'
        ELSE LTRIM(RTRIM(
            ISNULL(brk.FirstName, '') + 
            CASE WHEN brk.Midname IS NOT NULL AND brk.Midname <> '' THEN ' ' + brk.Midname ELSE '' END + 
            ISNULL(' ' + brk.LastName, '')
        ))
    END AS Nom_Broker,

    -- 4. Cronolog a de Fechas
    CONVERT(VARCHAR(10), bpi.PolEffDate, 111) AS Fec_Ini_Vig_Poliza,
    CONVERT(VARCHAR(10), bpi.PolExpDate, 111) AS Fec_Fin_Poliza,
    CONVERT(VARCHAR(10), bpi.PolEffDate, 111) AS Fec_Efec_Poliza,
    CONVERT(VARCHAR(10), ISNULL(inv.InvEffDate, bpi.PolEffDate), 111) AS Fec_Efec_Factura,
    CONVERT(VARCHAR(10), COALESCE(inv.InvDate, inv.InvEffDate, bpi.PolEffDate), 111) AS Fec_Reg_Factura,
    
    -- 5. Identificaci n y Detalles de Transacci n
    inv.InvNo AS Num_Factura,
    inv_attr.LineOfBus AS Cod_Lob_Factura,
    ISNULL(lnf.DescriptionLOBS, inv_attr.LineOfBus) AS Desc_Lob_Factura,
    inv_attr.TranType AS Cod_Tipo_Tran,
    ISNULL(tt.Description, inv_attr.TranType) AS Desc_Tipo_Tran,

    -- ESTADO DE LA FACTURA (Basado en el balance calculado abajo)
    CASE 
        WHEN inv.IsCancelled = 'Y' OR inv.VoidInvIdInv IS NOT NULL THEN 'ANULADA'
        WHEN ABS(final_calc.Balance_Final) < 0.01 THEN 'PAGADA'
        WHEN final_calc.Balance_Final > 0 THEN 'PENDIENTE'
        ELSE 'SALDO A FAVOR'
    END AS Estado_Factura,

    -- 6. Datos del Cliente
    cust.CustNo AS Cod_Cliente,
    COALESCE(NULLIF(LTRIM(RTRIM(cust.FirmNameCust)), ''), 
             ISNULL(cust.FirstName, '') + ' ' + ISNULL(cust.LastName, '')) AS Nom_Cliente,
    cust.Zipcode as Zip_Code,
      
    -- 7. INDICADORES FINANCIEROS
    CAST(ISNULL(inv_attr.Monto_Total_IT, 0) AS DECIMAL(18,2)) AS Monto_Factura,
    CAST(final_calc.Balance_Final AS DECIMAL(18,2)) AS Balance_Factura,
    gldiv.ShortName as CodDiv,
    gldept.ShortName as CodDept,
    cust.City as City,
    bpi.BillMethod as CodBillMethod,
    CAST(ISNULL(comm_ori.Comision_Pactada,0) AS DECIMAL(18,2)) as MtoCommOrig,
    CAST(ISNULL(com_bro.CommPagado,0) AS DECIMAL(18,2))        as MtoCommPag,
    ISNULL(com_bro.CantCommStmt,0)  as CantCommStmt,
    CAST( CASE WHEN ISNULL(com_bro.CantCommStmt,0) = 0 
               THEN ISNULL(comm_ori.Comision_Pactada,0)
               ELSE ISNULL(com_bro.CommPendiente,0) 
           END AS DECIMAL(18,2))    as MtoCommPend

FROM dbo.AFW_Invoice inv

-- PASO A: Obtener totales de la factura y detectar el m todo de cobro
CROSS APPLY (
    SELECT 
        MAX(it.LineOfBus) AS LineOfBus,
        MAX(it.TranType) AS TranType,
        MAX(it.BillMethod) AS BillMethod,
        SUM(it.GrossAmt) AS Monto_Total_IT,
        MAX(CASE WHEN it.NonPrRecipient = 'Y' THEN 1 ELSE 0 END) AS Tiene_NonAR
    FROM dbo.AFW_InvoiceTransaction it
    WHERE it.InvId = inv.InvId
) AS inv_attr

-- PASO B: Obtener el saldo real del Ledger (Cuenta 112)
CROSS APPLY (
    SELECT 
        SUM(ISNULL(glt.DebitAmt, 0) - ISNULL(glt.CreditAmt, 0)) AS Saldo_Neto_GL
    FROM dbo.AFW_GeneralLedgerTransaction glt
    WHERE glt.InvId = inv.InvId
      AND glt.GLNumber not in ('11241000')
      AND glt.GLNumber LIKE '112%'
      AND glt.IsPosted = 'Y'
) AS ledger

-- PASO C: L gica de Negocio para el Balance Final
CROSS APPLY (
    SELECT 
        CASE 
            -- Si es Direct Bill (como la 7475), el balance para el cliente es 0
            WHEN inv_attr.BillMethod = 'DB' THEN 0
            -- Si es Non-AR (como la 7031), solo mostramos lo que hay en el Ledger
            WHEN inv_attr.Tiene_NonAR = 1 THEN ISNULL(ledger.Saldo_Neto_GL, 0)
            -- Para todo lo dem s (Agency Bill, Pagos parciales como 4923), usamos el Ledger
            ELSE ISNULL(ledger.Saldo_Neto_GL, 0)
        END AS Balance_Final
) AS final_calc

-- PASO D: An lisis e Historial desde los Commission Statements (Broker Tipo 'B')
OUTER APPLY (
SELECT TOP 1
        -- 1. Agrupamos y calculamos el neto exclusivamente del lote con el cambio m s reciente
        sub.Total_Payable as CommOriginal,
        sub.Total_AmtPaidStmt as CommPagado,
        (sub.Total_Payable - sub.Total_AmtPaidStmt) AS CommPendiente,
        --sub.MtoCommStmtAct,
        -- Nos traemos el conteo global de statements hist ricos solo como dato informativo
        (SELECT COUNT(DISTINCT historic.PSHId) 
         FROM dbo.AFW_PayStatementDetail historic 
         WHERE historic.InvId = inv.InvId 
           AND historic.Method = 'P') AS CantCommStmt 
    FROM (
        SELECT 
            psd.PSHId,
            MAX(psd.ChangedDate) AS Ultima_Fecha_Lote,
            SUM(ISNULL(psd.Payable, 0)) AS Total_Payable,
            SUM(ISNULL(psd.AmtPaidStmt, 0)) AS Total_AmtPaidStmt,
            SUM(ISNULL(psd.PayableBal, 0)) AS MtoCommStmtAct
        FROM dbo.AFW_PayStatementDetail psd
        INNER JOIN dbo.AFW_PayStatementHeader psh ON psh.PSHId = psd.PSHId
        WHERE psh.StmtForType = 'B'
          AND psd.Method = 'P'
          AND psd.InvId = inv.InvId
        GROUP BY psd.PSHId
    ) AS sub
    ORDER BY sub.Ultima_Fecha_Lote DESC
) AS com_bro

-- PASO E: Extracci n de la expectativa original pactada (Broker Tipo 'B')
OUTER APPLY (
    SELECT 
        SUM(ISNULL(ic.CommAmt, 0)) AS Comision_Pactada
    FROM dbo.AFW_InvoiceCommission ic
    WHERE ic.InvId = inv.InvId
      AND ic.CommPersType = 'B'   
) AS comm_ori

-- Joins
INNER JOIN (
    SELECT *, ROW_NUMBER() OVER(PARTITION BY PolId ORDER BY PolEffDate DESC) as rn
    FROM dbo.AFW_BasicPolInfo
) bpi ON inv.PolId = bpi.PolId AND bpi.rn = 1

LEFT JOIN dbo.AFW_Broker brk ON bpi.BrokerCode = brk.BrokerCode
LEFT JOIN dbo.AFW_GeneralLedgerDivision gldiv ON bpi.GLDivCode = gldiv.GLDivCode
LEFT JOIN dbo.AFW_GeneralLedgerDepartment gldept ON bpi.GLDeptCode = gldept.GLDeptCode
LEFT JOIN dbo.AFW_Company comp ON bpi.CoCode = comp.CoCode
LEFT JOIN dbo.AFW_Customer cust ON bpi.CustId = cust.CustId
LEFT JOIN dbo.AFW_PrCode ps ON CAST(bpi.RenewalRptFlag AS VARCHAR(50)) = CAST(ps.Code AS VARCHAR(50)) AND ps.AttrCode = 'SST'
LEFT JOIN dbo.AFW_PrCode bm ON CAST(bpi.BillMethod AS VARCHAR(50)) = CAST(bm.Code AS VARCHAR(50)) AND bm.AttrCode = 'BM'
LEFT JOIN dbo.AFW_PrCode tob ON CAST(bpi.TypeOfBus AS VARCHAR(50)) = CAST(tob.Code AS VARCHAR(50)) AND tob.AttrCode = 'TB'
LEFT JOIN dbo.AFW_PrCode pt ON CAST(bpi.PolType AS VARCHAR(50)) = CAST(pt.Code AS VARCHAR(50)) AND pt.AttrCode = 'TP' 
LEFT JOIN dbo.AFW_PrCode tt ON CAST(inv_attr.TranType AS VARCHAR(50)) = CAST(tt.Code AS VARCHAR(50)) AND tt.AttrCode = 'TT'
LEFT JOIN AFW_LOBSetup lnf ON inv_attr.LineOfBus = lnf.NameLOBS