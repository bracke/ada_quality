package Ada_Quality.Candidate_Sources.Testing is
   --  Explicit protocol fault fixtures, independent of the required real producer integration.
   procedure Check;
   --  Exercise source resolution, staging, rejection and durable scope isolation.
   procedure Serve;
   --  Serve one controlled test response through an ordinary bounded child process.
end Ada_Quality.Candidate_Sources.Testing;
