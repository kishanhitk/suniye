# Cohere Transcribe 2 Nano, Core ML conversion

- Upstream model: `CohereLabs/cohere-transcribe-2.0-nano`
- Source revision: `5c711e69110b7a9759876fe2e1ad4d831ab7bdc8`
- Source: https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano
- License: Apache License, Version 2.0 (https://www.apache.org/licenses/LICENSE-2.0)
- Changes: Suniye converted the weights to Core ML `mlprogram` packages for iOS 18 and later, with int8 linear symmetric weights per output channel, several encoder input lengths, an int8 token embedding table outside the decoder, and an RMSNorm form that float16 can hold. The export script is `scripts/cohere_coreml_export/export.py` in the Suniye repository.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use
these model weights except in compliance with the License. You may obtain a copy
of the License at http://www.apache.org/licenses/LICENSE-2.0.

Unless required by applicable law or agreed to in writing, software distributed
under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
CONDITIONS OF ANY KIND, either express or implied. See the License for the
specific language governing permissions and limitations under the License.
