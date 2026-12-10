with Database.Transactions;

--  Atomic introduction of fenced heads for the strictly prepared schema-7 operation journal.
private package Ada_Quality.Storage.Operation_Migrations is
   --  Validation and atomic annotation of existing schema-7 prepared allocations.
   procedure Add_Heads (Item : in out Store; Tx : in out Database.Transactions.Transaction);
   --  Validate legacy preparations and annotate their existing allocations without changing identities or events.
   --  @param Item Exclusive store whose schemas have been loaded by the migration owner.
   --  @param Tx Caller's active migration write transaction; the caller owns commit and rollback.
end Ada_Quality.Storage.Operation_Migrations;
