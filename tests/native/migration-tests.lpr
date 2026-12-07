program MigrationNativeTests;

{$mode delphi}{$H+}

uses cthreads, SysUtils, BaseUnix,
  mormot.core.base, mormot.core.test, mormot.db.raw.sqlite3,
  mormot.db.raw.sqlite3.static, mmigration.tests.native,
  mmigration.tests.fixture, mmigration.tests.contracts;

type
  TMigrationSuite = class(TSynTestsLogged)
  published
    procedure Migration;
  end;

procedure TMigrationSuite.Migration;
begin
  AddCase(TMigrationManagerTests);
  AddCase(TMigrationContractTests);
end;

procedure PrintRuntime(const Sql: RawUtf8);
var Db: TSqlDataBase; V: RawUtf8;
begin
  Db := TSqlDataBase.Create(':memory:');
  try
    Db.Execute(Sql,V);
    WriteLn(V);
  finally Db.Free; end;
end;

begin
  fpUmask(&077);
  if (ParamCount=3) and (ParamStr(1)='--migration-manager-lab') then
    ExitCode := RunMigrationManagerLab(ParamStr(2),ParamStr(3))
  else if (ParamCount=1) and (ParamStr(1)='--sqlite-version') then
    PrintRuntime('SELECT sqlite_version()')
  else if (ParamCount=1) and (ParamStr(1)='--sqlite-source-id') then
    PrintRuntime('SELECT sqlite_source_id()')
  else
    TMigrationSuite.RunAsConsole('Migration Manager - native tests');
end.
