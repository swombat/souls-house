# Field tables, their columns and rows: every route that names a table.
module ApiV1CrossAccountSweep

  # A table with two columns and one row. A resident's own table where a
  # resident's case needs one (it discards only tables it made).
  def self.sweep_field_table(side, kind = :human)
    by = kind == :resident ? side.resident : side.user
    table = FieldTable.create_in!(side.account, name: "Posts", by:, columns: [ { key: "platform" }, { key: "extra" } ])
    row = table.add_rows!([ { "platform" => "x" } ], by:).first
    [ table, row ]
  end

  def self.sweep_column_keys(table)
    table.reload.columns.map { |column| column["key"] || column[:key] }
  end

  sweep "GET /api/v1/field_tables/:id" do |side, _kind|
    { path: "/api/v1/field_tables/#{sweep_field_table(side).first.to_param}" }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field_tables/:id" do |side, _kind|
      table, = sweep_field_table(side)
      { path: "/api/v1/field_tables/#{table.to_param}", params: { name: "Renamed" }, effect: -> { table.reload.name == "Renamed" } }
    end
  end

  sweep "DELETE /api/v1/field_tables/:id", own: :no_content do |side, kind|
    table, = sweep_field_table(side, kind)
    { path: "/api/v1/field_tables/#{table.to_param}", effect: -> { !FieldTable.kept.exists?(table.id) } }
  end

  sweep "POST /api/v1/field_tables/:field_table_id/columns", own: :created do |side, _kind|
    table, = sweep_field_table(side)
    { path: "/api/v1/field_tables/#{table.to_param}/columns", params: { key: "views", type: "number" },
      effect: -> { sweep_column_keys(table).include?("views") } }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field_tables/:field_table_id/columns/:key" do |side, _kind|
      table, = sweep_field_table(side)
      { path: "/api/v1/field_tables/#{table.to_param}/columns/extra", params: { new_key: "renamed" },
        effect: -> { sweep_column_keys(table) == %w[platform renamed] } }
    end
  end

  sweep "DELETE /api/v1/field_tables/:field_table_id/columns/:key" do |side, _kind|
    table, = sweep_field_table(side)
    { path: "/api/v1/field_tables/#{table.to_param}/columns/extra", effect: -> { sweep_column_keys(table) == %w[platform] } }
  end

  sweep "GET /api/v1/field_tables/:field_table_id/rows" do |side, _kind|
    { path: "/api/v1/field_tables/#{sweep_field_table(side).first.to_param}/rows" }
  end

  sweep "POST /api/v1/field_tables/:field_table_id/rows", own: :created do |side, _kind|
    table, = sweep_field_table(side)
    { path: "/api/v1/field_tables/#{table.to_param}/rows", params: { data: { platform: "y" } },
      effect: -> { table.live_rows.count == 2 } }
  end

  sweep "POST /api/v1/field_tables/:field_table_id/rows/bulk", own: :created do |side, _kind|
    table, = sweep_field_table(side)
    { path: "/api/v1/field_tables/#{table.to_param}/rows/bulk", params: { rows: [ { platform: "a" }, { platform: "b" } ] },
      effect: -> { table.live_rows.count == 3 } }
  end

  sweep "GET /api/v1/field_tables/:field_table_id/rows/:id" do |side, _kind|
    table, row = sweep_field_table(side)
    { path: "/api/v1/field_tables/#{table.to_param}/rows/#{row.to_param}" }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field_tables/:field_table_id/rows/:id" do |side, _kind|
      table, row = sweep_field_table(side)
      { path: "/api/v1/field_tables/#{table.to_param}/rows/#{row.to_param}", params: { data: { platform: "z" } },
        effect: -> { row.reload.data["platform"] == "z" } }
    end
  end

  sweep "DELETE /api/v1/field_tables/:field_table_id/rows/:id", own: :no_content do |side, _kind|
    table, row = sweep_field_table(side)
    { path: "/api/v1/field_tables/#{table.to_param}/rows/#{row.to_param}", effect: -> { row.reload.discarded? } }
  end

end
