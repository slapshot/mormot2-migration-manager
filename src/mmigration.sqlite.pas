{ Compatibility names for the original SQLite-only candidate. New consumers
  should use mormot.ext.migration and mormot.ext.migration.sqlite directly. }
unit mmigration.sqlite;

{$mode delphi}{$H+}

interface

uses mormot.ext.migration, mormot.ext.migration.sqlite;

type
  TDatabaseMigration = mormot.ext.migration.TDatabaseMigration;
  TMigrationRegistry = mormot.ext.migration.sqlite.TSqliteMigrationRegistry;
  TMigrationStatus = mormot.ext.migration.TMigrationStatus;
  TDatabaseMigrationManager = mormot.ext.migration.sqlite.TSqliteMigrationManager;

implementation
end.
