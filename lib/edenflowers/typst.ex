defmodule Edenflowers.Typst do
  @moduledoc """
  Renders the PDFs in `priv/receipts` (receipts and invoices) with the Typst
  CLI. Fonts and Typst packages are vendored there, so rendering never
  reaches the network: in tests, CI or the release image.
  """

  @typst_bin "typst"

  @doc """
  Compiles `entry` (a .typ file in `priv/receipts`), passing `payload` as JSON
  under the Typst input key given by `input`. Returns PDF bytes by default.
  With `format: "png"`, returns the first page as PNG bytes at `ppi` (default 96).
  """
  def render(entry, input, payload, opts \\ []) do
    format = Keyword.get(opts, :format, "pdf")
    dir = Path.join(:code.priv_dir(:edenflowers), "receipts")

    args =
      [
        "compile",
        Path.join(dir, entry),
        "-",
        "--format",
        format,
        "--font-path",
        Path.join(dir, "fonts"),
        "--package-path",
        Path.join(dir, "packages"),
        "--input",
        input <> "=" <> Jason.encode!(payload)
      ] ++ if(format == "png", do: ["--pages", "1", "--ppi", to_string(Keyword.get(opts, :ppi, 96))], else: [])

    # Keep stderr separate: merging it would corrupt the PDF bytes on stdout.
    case cmd_unlinked(args) do
      {pdf, 0} -> {:ok, pdf}
      {output, status} -> {:error, {:typst_failed, status, output}}
    end
  end

  # A caller killed mid-render (a cancelled or torn-down LiveView preview) would
  # otherwise kill the port as typst launches, and erl_child_setup prints
  # "failed with error 32". Unlinked, the render finishes and its result is dropped.
  defp cmd_unlinked(args) do
    {pid, ref} =
      spawn_monitor(fn ->
        exit({:typst_result, System.cmd(@typst_bin, args, env: Edenflowers.ChildEnv.without_secrets())})
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:typst_result, result}} -> result
      {:DOWN, ^ref, :process, ^pid, reason} -> exit(reason)
    end
  end
end
