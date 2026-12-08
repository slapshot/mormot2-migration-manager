{ Semantic persistence boundary. All operations use the same exclusively
  leased connection. Implementations must preserve the migration contract. }
unit mormot.ext.migration.backend;

{$mode delphi}{$H+}

interface

uses mormot.core.base;

type
  TMigrationLedgerRow = record
    FromVersion, ToVersion, DurationMs: Int64;
    Id, DefinitionHash, AppliedAtUtc, BuildId: RawUtf8;
  end;

  /// Owned by the caller of OpenHistory. Close before any mutation.
  TMigrationHistoryReader = class abstract
  public
    function Next(out Row: TMigrationLedgerRow): Boolean; virtual; abstract;
  end;

  /// Borrowed by the core manager. No generic SQL translation is promised.
  TMigrationBackend = class abstract
  public
    function LedgerIdentity: RawUtf8; virtual; abstract;
    function TransactionActive: Boolean; virtual; abstract;
    procedure BeginWrite; virtual; abstract;
    procedure CommitWrite; virtual; abstract;
    procedure RollbackWrite; virtual; abstract;
    function ApplicationId: Int64; virtual; abstract;
    function CurrentVersion: Int64; virtual; abstract;
    procedure SetVersion(Version: Integer); virtual; abstract;
    function HasHistory: Boolean; virtual; abstract;
    procedure CreateHistory; virtual; abstract;
    procedure ValidateHistorySchema; virtual; abstract;
    function OpenHistory: TMigrationHistoryReader; virtual; abstract;
    procedure ExecuteStatement(const SQL: RawUtf8); virtual; abstract;
    function CheckStatement(const SQL: RawUtf8): Int64; virtual; abstract;
    procedure CheckIntegrity; virtual; abstract;
    procedure RecordSuccess(const Id, Hash, BuildId: RawUtf8;
      FromVersion, ToVersion: Integer; Duration: Int64); virtual; abstract;
  end;

implementation
end.
