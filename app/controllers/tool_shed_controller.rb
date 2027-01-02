class ToolShedController < ApplicationController

  include CompressedWhenPublic

  allow_unauthenticated_access

  def index
    @link_preview = LinkPreview.for(:tool_shed)
    tools = ToolShedEntry.all.map { |entry| entry.except(:body_html) }
    plain_page :tool_shed, tools: tools
    render inertia: "tool-shed/index", props: { tools: }
  end

  def show
    tool = ToolShedEntry.find(params[:slug])
    @link_preview = LinkPreview.for_tool_shed_entry(tool)
    plain_page :tool_shed_tool, tool: tool
    render inertia: "tool-shed/show", props: { tool:, description: @link_preview.description }
  end

end
