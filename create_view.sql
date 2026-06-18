CREATE VIEW ands.quicke_searchview AS
SELECT
    ROW_NUMBER() OVER () AS row_id,
    orga.id   AS org_id,
    orga.name AS org_name,

    CASE
        -- Case 1 with WHERE condition
        WHEN orga.id = 1 THEN (
            SELECT ir.id
            FROM and.irg ir
            WHERE ir.org_id = orga.id
            AND ir.status = 'ACTIVE'
            LIMIT 1
        )

        -- Case 2 with different WHERE condition
        WHEN orga.id = 2 THEN (
            SELECT ir.code
            FROM and.irg ir
            WHERE ir.org_id = orga.id
            AND ir.type = 'PRIMARY'
            LIMIT 1
        )

        -- Case 3 with another WHERE condition
        WHEN orga.id = 3 THEN (
            SELECT ir.description
            FROM and.irg ir
            WHERE ir.org_id = orga.id
            AND ir.created_date > CURRENT_DATE - INTERVAL '30 days'
            LIMIT 1
        )

        ELSE NULL
    END AS irg_value

FROM and.organization orga;


CREATE VIEW and_quicke_searchview AS
SELECT 
    ROW_NUMBER() OVER () AS "ROW_ID",
    R1.*
FROM (
    SELECT 
        a1.org_id AS "ORGANIZATION_ID",
        a1.name AS "NAME",
        addr.city AS "CITY",

        CONCAT(
            CAST(a1.org_id AS VARCHAR),
            CONCAT(' | ',
                CONCAT(
                    COALESCE(a1.name, ''),
                    CONCAT(' | ',
                        CONCAT(
                            COALESCE(a1.acct, ''),
                            CONCAT(' | ',
                                COALESCE(addr.city, '')
                            )
                        )
                    )
                )
            )
        ) AS "SEARCH_TEXT"

    FROM organization a1
    LEFT JOIN address addr 
        ON a1.addr_id = addr.addr_id
) R1;