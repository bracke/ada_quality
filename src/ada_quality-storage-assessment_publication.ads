with Ada_Quality.Types;
with Database.Transactions;

--  The shared assessment publisher, called only after the owning lifecycle has admitted publication.
private package Ada_Quality.Storage.Assessment_Publication is
   --  One implementation of legacy and fenced-operation evidence writes.
   procedure Write_Within
     (Item : in out Store; Tx : in out Database.Transactions.Transaction;
      Value : Ada_Quality.Types.Assessment; Run_Id : Positive);
   --  Write the terminal run, children and publication event without committing or external work.
   --  @param Item Exclusive store handle whose caller serializes access.
   --  @param Tx Caller's active write transaction; the caller owns rollback and commit.
   --  @param Value Complete validated terminal evidence.
   --  @param Run_Id Exact existing allocation, or a new identity reserved by the legacy caller.
end Ada_Quality.Storage.Assessment_Publication;
