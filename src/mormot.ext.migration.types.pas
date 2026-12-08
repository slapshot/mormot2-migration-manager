{ Generic read-only migration report DTOs. }
unit mormot.ext.migration.types;

{$mode delphi}{$H+}

interface

type
  TMigrationStepInfo = record
    Id, DefinitionHash: string;
    FromVersion, ToVersion: Integer;
  end;
  TMigrationSteps = array of TMigrationStepInfo;

  TMigrationHistoryEntry = record
    Step: TMigrationStepInfo;
    AppliedAtUtc, BuildId: string;
    DurationMs: Int64;
  end;
  TMigrationHistory = array of TMigrationHistoryEntry;

  TDatabaseMigrationReport = record
    CurrentVersion, TargetVersion, Pending: Integer;
    HasHistory: Boolean;
    Steps: TMigrationSteps;
    History: TMigrationHistory;
  end;

implementation
end.
