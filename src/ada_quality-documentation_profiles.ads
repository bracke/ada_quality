with Ada_Quality.Reporting;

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
end Ada_Quality.Documentation_Profiles;
