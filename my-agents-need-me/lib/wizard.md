Ask the user about each open item below with the AskUserQuestion tool.

- Ask one question per item. Put at most 4 questions in one call. For more items, make more calls in id order.
- Set the header to "Item N". N is the item id.
- Start the question text with "Item N:" and the summary.
- Set multiSelect to false.
- Give 2 to 4 options per question. Write them from what you know about the work.
- For a question or a decision, give the concrete choices.
- For a report, such as unverified work, a failure, or an action that others can see, give options such as "Accept", "Fix it now", and "Tell me more".
- Make one option "Dismiss". It closes the item with no action. It counts in the limit of 4.
- Do not add an "Other" option. The tool adds a free-text option.

After the last call, act on the answers exactly as if the user typed them as a prompt. Do nothing for a dismissed item. Leave an item that the user skipped.

End your reply with the footer below, verbatim.

If the AskUserQuestion tool is not available, output the items and the footer as a markdown list instead. Then stop.
