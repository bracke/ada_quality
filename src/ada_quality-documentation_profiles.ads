with Ada_Quality.Reporting;
with Ada_Quality.Types;

--  Bind candidate documentation checks to the registered measurement method.
package Ada_Quality.Documentation_Profiles is
   type Method is (Default_Style, Leading);
   --  GNATdoc invocation recorded by the registered assessor.
   --  @enum Default_Style Run the original warning check with GNATdoc defaults.
   --  @enum Leading Run the explicit leading-comment check.
   function Current return Method;
   --  Candidate mode for this task, initially Leading.
   --  @return The method used for both execution and profile identity.
   procedure Bind (Snapshot : Reporting.Session; Run, Project : Positive; Source, Policy : String);
   --  Select once per candidate worker from an exact completed registered assessment.
   --  @param Snapshot Validated owner database.
   --  @param Run Original baseline run.
   --  @param Project Registered project.
   --  @param Source Planned source fingerprint.
   --  @param Policy Planned policy fingerprint.
   procedure Confirm_Documentation (Identity, Source, Report : String);
   --  Bind the exact candidate after the coordinator proves the inventory delta.
   --  @param Identity Validated candidate identity.
   --  @param Source Unchanged registered source fingerprint.
   --  @param Report Registered aggregate coverage report.
   function Inherited (Identity, Source, Toolchain : String) return Types.Indicator_Result;
   --  Retrieve measured coverage only for the confirmed candidate and matching baseline.
   --  @return The original TST-03 verdict with provenance, or a not-run result.
end Ada_Quality.Documentation_Profiles;
